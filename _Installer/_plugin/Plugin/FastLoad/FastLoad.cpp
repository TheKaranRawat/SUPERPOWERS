// FastLoad: in-memory save reads + save-load sampling profiler for Civ5 (32-bit). Needs MinHook and dbghelp.
// FastLoad.ini and FastLoad.log live in the same folder as the DLL.
#define _WIN32_WINNT 0x0601
#include <windows.h>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <cwchar>
#include <string>
#include <map>
#include <vector>
#include <algorithm>
#include <tlhelp32.h>
#include <dbghelp.h>
#include "MinHook.h"

struct File { unsigned reads, writes; LONGLONG ticks, bytesR, bytesW, opened, size, pos; char* data; };
static std::map<HANDLE, File> g_files;  // save files only
static CRITICAL_SECTION g_lock;
static std::wstring g_dir;
static int g_cache = 1, g_profile = 1, g_seconds = 20;
static HANDLE g_loading;  // signalled when a save is being fully read
static decltype(&CreateFileW) oCreateW;
static decltype(&CreateFileA) oCreateA;
static decltype(&ReadFile)    oRead;
static decltype(&WriteFile)   oWrite;
static decltype(&CloseHandle) oClose;
static decltype(&SetFilePointer)   oSeek;
static decltype(&SetFilePointerEx) oSeekEx;

static LONGLONG Now() { LARGE_INTEGER t; QueryPerformanceCounter(&t); return t.QuadPart; }
static double Ms(LONGLONG t) { LARGE_INTEGER f; QueryPerformanceFrequency(&f); return t * 1000.0 / f.QuadPart; }
static bool IsSave(const wchar_t* p) {
    size_t n = p ? wcslen(p) : 0;
    return n > 9 && _wcsicmp(p + n - 9, L".Civ5Save") == 0;
}
static void Opened(HANDLE h, const wchar_t* path, DWORD access, DWORD flags) {
    if (h == INVALID_HANDLE_VALUE) return;
    DWORD err = GetLastError();
    bool save = IsSave(path);
    File f = {};
    LARGE_INTEGER t, size;
    QueryPerformanceCounter(&t);
    f.opened = t.QuadPart;
    bool readOnly = !(access & (GENERIC_WRITE | GENERIC_ALL | FILE_WRITE_DATA | FILE_APPEND_DATA)) &&
                    !(flags & (FILE_FLAG_OVERLAPPED | FILE_FLAG_NO_BUFFERING));
    if (save && g_cache && readOnly && GetFileSizeEx(h, &size) &&
        size.QuadPart > 0 && size.QuadPart < (128 << 20)) {
        f.data = (char*)malloc((size_t)size.QuadPart);
        DWORD got = 0;
        if (f.data && oRead(h, f.data, size.LowPart, &got, nullptr) && got == size.LowPart) {
            f.size = got;
        } else {
            free(f.data); f.data = nullptr;
            LARGE_INTEGER zero = {};
            oSeekEx(h, zero, nullptr, FILE_BEGIN);
        }
    }
    EnterCriticalSection(&g_lock);
    auto it = g_files.find(h);  // handle value reused
    if (it != g_files.end()) { free(it->second.data); g_files.erase(it); }
    if (save) g_files[h] = f;
    LeaveCriticalSection(&g_lock);
    SetLastError(err);
}
static void Count(File& f, LONGLONG ticks, DWORD bytes, bool write) {  // call under lock
    f.ticks += ticks;
    if (write) { f.writes++; f.bytesW += bytes; }
    else {
        f.bytesR += bytes;
        if (++f.reads == 10000 && g_profile) SetEvent(g_loading);  // full load, not a header peek
    }
}

static HANDLE WINAPI hCreateW(LPCWSTR p, DWORD a, DWORD sh, LPSECURITY_ATTRIBUTES sa, DWORD d, DWORD fl, HANDLE t) {
    HANDLE h = oCreateW(p, a, sh, sa, d, fl, t);
    Opened(h, p, a, fl);
    return h;
}
static HANDLE WINAPI hCreateA(LPCSTR p, DWORD a, DWORD sh, LPSECURITY_ATTRIBUTES sa, DWORD d, DWORD fl, HANDLE t) {
    HANDLE h = oCreateA(p, a, sh, sa, d, fl, t);
    DWORD err = GetLastError();
    wchar_t w[1024];
    bool ok = p && MultiByteToWideChar(CP_ACP, 0, p, -1, w, 1024) > 0;
    SetLastError(err);
    Opened(h, ok ? w : nullptr, a, fl);
    return h;
}
static BOOL WINAPI hRead(HANDLE h, LPVOID b, DWORD n, LPDWORD got, LPOVERLAPPED o) {
    EnterCriticalSection(&g_lock);
    auto it = g_files.find(h);
    if (it != g_files.end() && it->second.data) {
        File& f = it->second;
        LONGLONG at = o ? (((LONGLONG)o->OffsetHigh << 32) | o->Offset) : f.pos;
        DWORD len = 0;
        if (at < f.size) len = (DWORD)(f.size - at < n ? f.size - at : n);
        if (len) memcpy(b, f.data + at, len);
        f.pos = at + len;
        Count(f, 0, len, false);
        LeaveCriticalSection(&g_lock);
        if (got) *got = len;
        return TRUE;
    }
    LeaveCriticalSection(&g_lock);
    LONGLONG t = Now();
    BOOL ok = oRead(h, b, n, got, o);
    t = Now() - t;
    DWORD err = GetLastError();
    EnterCriticalSection(&g_lock);
    it = g_files.find(h);
    if (it != g_files.end()) Count(it->second, t, (ok && got) ? *got : 0, false);
    LeaveCriticalSection(&g_lock);
    SetLastError(err);
    return ok;
}
static BOOL WINAPI hWrite(HANDLE h, LPCVOID b, DWORD n, LPDWORD put, LPOVERLAPPED o) {
    LONGLONG t = Now();
    BOOL ok = oWrite(h, b, n, put, o);
    t = Now() - t;
    DWORD err = GetLastError();
    EnterCriticalSection(&g_lock);
    auto it = g_files.find(h);
    if (it != g_files.end()) Count(it->second, t, (ok && put) ? *put : 0, true);
    LeaveCriticalSection(&g_lock);
    SetLastError(err);
    return ok;
}
static bool Seek(HANDLE h, LONGLONG dist, DWORD method, LONGLONG* r) {
    bool cached = false;
    EnterCriticalSection(&g_lock);
    auto it = g_files.find(h);
    if (it != g_files.end() && it->second.data) {
        File& f = it->second;
        LONGLONG to = dist + (method == FILE_BEGIN ? 0 : method == FILE_CURRENT ? f.pos : f.size);
        cached = true;
        *r = to < 0 ? -1 : (f.pos = to);
    }
    LeaveCriticalSection(&g_lock);
    return cached;
}
static DWORD WINAPI hSeek(HANDLE h, LONG lo, PLONG hi, DWORD method) {
    LONGLONG dist = hi ? (LONGLONG)(((ULONGLONG)(DWORD)*hi << 32) | (DWORD)lo) : lo, r;
    if (!Seek(h, dist, method, &r)) return oSeek(h, lo, hi, method);
    if (r < 0) { SetLastError(ERROR_NEGATIVE_SEEK); return INVALID_SET_FILE_POINTER; }
    if (hi) *hi = (LONG)(r >> 32);
    SetLastError(NO_ERROR);
    return (DWORD)r;
}
static BOOL WINAPI hSeekEx(HANDLE h, LARGE_INTEGER dist, PLARGE_INTEGER out, DWORD method) {
    LONGLONG r;
    if (!Seek(h, dist.QuadPart, method, &r)) return oSeekEx(h, dist, out, method);
    if (r < 0) { SetLastError(ERROR_NEGATIVE_SEEK); return FALSE; }
    if (out) out->QuadPart = r;
    return TRUE;
}
static FILE* Log() { return _wfopen((g_dir + L"FastLoad.log").c_str(), L"a"); }
static BOOL WINAPI hClose(HANDLE h) {
    File s = {};
    bool found = false;
    EnterCriticalSection(&g_lock);
    auto it = g_files.find(h);
    if (it != g_files.end()) { s = it->second; found = true; g_files.erase(it); }
    LeaveCriticalSection(&g_lock);
    BOOL ok = oClose(h);
    if (found) {
        DWORD err = GetLastError();
        if (FILE* f = Log()) {
            fprintf(f, "save %s open %.1f ms, in I/O %.1f ms, reads %u (%lld B), writes %u (%lld B)\n",
                    s.data ? "cached" : "direct", Ms(Now() - s.opened), Ms(s.ticks),
                    s.reads, s.bytesR, s.writes, s.bytesW);
            fclose(f);
        }
        SetLastError(err);
        free(s.data);
    }
    return ok;
}

struct Module { DWORD base, end; char name[64]; };
struct Sample { DWORD eip, ret[5]; };
struct Thread { DWORD id; HANDLE h; ULONG64 cycles; unsigned idle; std::vector<Sample> s; };
static std::vector<Module> Modules() {
    std::vector<Module> v;
    HANDLE snap = CreateToolhelp32Snapshot(TH32CS_SNAPMODULE, GetCurrentProcessId());
    MODULEENTRY32 e = { sizeof(e) };
    if (snap == INVALID_HANDLE_VALUE) return v;
    for (BOOL more = Module32First(snap, &e); more; more = Module32Next(snap, &e)) {
        Module m = { (DWORD)e.modBaseAddr, (DWORD)e.modBaseAddr + e.modBaseSize, {} };
        strncpy(m.name, e.szModule, 63);
        v.push_back(m);
    }
    oClose(snap);
    return v;
}
static const Module* Find(const std::vector<Module>& v, DWORD a) {
    for (auto& m : v) if (a >= m.base && a < m.end) return &m;
    return nullptr;
}
// Guess a function start: aligned address after int3 padding, or a standard prologue.
static DWORD FunctionStart(const Module& m, DWORD a) {
    for (DWORD p = a & ~0xFu; p > m.base + 0x1000 && a - p < 0x4000; p -= 16) {
        unsigned char b[4]; SIZE_T n;
        if (!ReadProcessMemory(GetCurrentProcess(), (void*)(p - 1), b, 4, &n)) break;
        if (b[0] == 0xCC || (b[1] == 0x55 && b[2] == 0x8B && b[3] == 0xEC)) return p;
    }
    return a & ~0x3Fu;
}
static std::string Name(const std::vector<Module>& v, DWORD a) {
    const Module* m = Find(v, a);
    if (!m) return "unknown";
    char buf[sizeof(SYMBOL_INFO) + 256] = {}, out[400];
    SYMBOL_INFO* sym = (SYMBOL_INFO*)buf;
    sym->SizeOfStruct = sizeof(SYMBOL_INFO); sym->MaxNameLen = 255;
    DWORD64 off = 0;
    if (SymFromAddr(GetCurrentProcess(), a, &off, sym) && off < 0x2000)
        snprintf(out, sizeof(out), "%s!%s", m->name, sym->Name);
    else
        snprintf(out, sizeof(out), "%s func+0x%lX", m->name, FunctionStart(*m, a) - m->base);
    return out;
}
static void List(FILE* f, const char* title, const std::map<std::string, unsigned>& hits, size_t total) {
    std::vector<std::pair<unsigned, std::string> > rows;
    for (auto& e : hits) rows.push_back(std::make_pair(e.second, e.first));
    std::sort(rows.rbegin(), rows.rend());
    fprintf(f, "%s\n", title);
    for (size_t i = 0; i < rows.size() && i < 25; i++)
        fprintf(f, "  %5.1f%%  %s\n", rows[i].first * 100.0 / total, rows[i].second.c_str());
}
static bool Hotkey() {  // Ctrl+F11, while the game is in front
    DWORD pid = 0;
    GetWindowThreadProcessId(GetForegroundWindow(), &pid);
    return pid == GetCurrentProcessId() && (GetAsyncKeyState(VK_CONTROL) & 0x8000) &&
           (GetAsyncKeyState(VK_F11) & 0x8000);
}
// Samples every busy thread. Nothing may allocate or lock while a thread is suspended.
static void Profile(bool manual) {
    std::vector<Module> mods = Modules(), game;
    DWORD exe = (DWORD)GetModuleHandleW(nullptr);
    for (auto& m : mods) if (m.base == exe || strstr(m.name, "CvGame") || strstr(m.name, "lua51")) game.push_back(m);
    // Known idle-wait loop of the engine's job system (only if this exe matches).
    bool knownExe = memcmp((void*)(exe + 0x5F33), "\xF3\x90", 2) == 0;
    std::vector<Thread> threads;
    HANDLE snap = CreateToolhelp32Snapshot(TH32CS_SNAPTHREAD, 0);
    THREADENTRY32 e = { sizeof(e) };
    for (BOOL more = Thread32First(snap, &e); more; more = Thread32Next(snap, &e)) {
        if (e.th32OwnerProcessID != GetCurrentProcessId() || e.th32ThreadID == GetCurrentThreadId()) continue;
        Thread t = { e.th32ThreadID, OpenThread(THREAD_SUSPEND_RESUME | THREAD_GET_CONTEXT |
                     THREAD_QUERY_INFORMATION, FALSE, e.th32ThreadID), 0, 0 };
        if (t.h) { QueryThreadCycleTime(t.h, &t.cycles); threads.push_back(t); }
    }
    oClose(snap);
    static DWORD stack[2048];
    ULONGLONG start = GetTickCount64(), stop = start + (manual ? 600 : g_seconds) * 1000ULL;
    bool released = false;
    while (GetTickCount64() < stop) {
        Sleep(5);
        if (manual) {
            if (!Hotkey()) released = true;
            else if (released) break;
        }
        for (auto& t : threads) {
            ULONG64 c = 0;
            if (!QueryThreadCycleTime(t.h, &c) || c - t.cycles < 1000000) continue;
            t.cycles = c;
            if (SuspendThread(t.h) == (DWORD)-1) continue;
            CONTEXT ctx = {};
            ctx.ContextFlags = CONTEXT_CONTROL;
            BOOL got = GetThreadContext(t.h, &ctx);
            SIZE_T words = 0, n = 0;
            while (got && words < 2048 &&
                   ReadProcessMemory(GetCurrentProcess(), (char*)ctx.Esp + words * 4, stack + words, 256, &n))
                words += 64;
            ResumeThread(t.h);
            if (!got) continue;
            Sample x = {};
            x.eip = ctx.Eip;
            int depth = 0;
            for (size_t i = 0; i < words && depth < 5; i++) {  // likely return addresses
                const Module* m = Find(game, stack[i]);
                if (!m || stack[i] < m->base + 0x1000) continue;
                unsigned char b[6];
                if (ReadProcessMemory(GetCurrentProcess(), (void*)(stack[i] - 6), b, 6, &n) &&
                    (b[1] == 0xE8 || b[0] == 0xFF || b[4] == 0xFF)) x.ret[depth++] = stack[i];
            }
            if (knownExe && ((x.eip >= exe + 0x5F2E && x.eip < exe + 0x5F3A) ||
                             x.ret[0] == exe + 0x5F48 || x.ret[0] == exe + 0x5F61)) t.idle++;
            else t.s.push_back(x);
        }
    }
    double seconds = (GetTickCount64() - start) / 1000.0;
    for (auto& t : threads) oClose(t.h);
    FILE* f = Log();
    if (!f) return;
    mods = Modules();
    SymSetOptions(SYMOPT_UNDNAME | SYMOPT_DEFERRED_LOADS);
    SymInitialize(GetCurrentProcess(), nullptr, TRUE);
    std::sort(threads.begin(), threads.end(), [](const Thread& a, const Thread& b) { return a.s.size() > b.s.size(); });
    fprintf(f, "==== %s profile, %.1f s ====\n", manual ? "hotkey" : "load", seconds);
    std::map<DWORD, std::string> names;
    auto name = [&](DWORD a) -> const std::string& {
        std::string& r = names[a];
        if (r.empty()) r = Name(mods, a);
        return r;
    };
    DWORD window = 0;
    for (HWND w = GetTopWindow(nullptr); w && !window; w = GetWindow(w, GW_HWNDNEXT)) {
        DWORD pid = 0, tid = GetWindowThreadProcessId(w, &pid);
        if (pid == GetCurrentProcessId() && IsWindowVisible(w)) window = tid;
    }
    for (size_t k = 0; k < threads.size() && k < 3; k++) {
        Thread& t = threads[k];
        if (t.s.empty()) break;
        std::map<std::string, unsigned> self, inclusive;
        for (auto& x : t.s) {
            self[name(x.eip)]++;
            std::map<std::string, int> seen;
            if (Find(game, x.eip)) seen[name(x.eip)];
            for (DWORD r : x.ret) if (r) seen[name(r - 1)];
            for (auto& q : seen) inclusive[q.first]++;
        }
        fprintf(f, "## thread %lu%s: %u working samples, %u idle-spin samples dropped\n", t.id,
                t.id == window ? " (game window)" : "", (unsigned)t.s.size(), t.idle);
        List(f, "-- running here --", self, t.s.size());
        List(f, "-- on the call stack (approximate) --", inclusive, t.s.size());
    }
    SymCleanup(GetCurrentProcess());
    fclose(f);
}
template <class T> static void Hook(const char* name, T detour, T* original) {
    MH_CreateHookApi(L"kernel32", name, (LPVOID)detour, (LPVOID*)original);
}
static DWORD WINAPI Init(LPVOID) {
    std::wstring ini = g_dir + L"FastLoad.ini";
    g_cache  = GetPrivateProfileIntW(L"FastLoad", L"CacheSaves", 1, ini.c_str());
    g_profile = GetPrivateProfileIntW(L"FastLoad", L"Profile", 1, ini.c_str());
    g_seconds = GetPrivateProfileIntW(L"FastLoad", L"ProfileSeconds", 20, ini.c_str());
    if (FILE* f = Log()) { fprintf(f, "==== FastLoad started: CacheSaves=%d Profile=%d ProfileSeconds=%d ====\n", g_cache, g_profile, g_seconds); fclose(f); }
    if (MH_Initialize() != MH_OK) return 1;
    Hook("CreateFileW", &hCreateW, &oCreateW);
    Hook("CreateFileA", &hCreateA, &oCreateA);
    Hook("ReadFile", &hRead, &oRead);
    Hook("WriteFile", &hWrite, &oWrite);
    Hook("SetFilePointer", &hSeek, &oSeek);
    Hook("SetFilePointerEx", &hSeekEx, &oSeekEx);
    Hook("CloseHandle", &hClose, &oClose);
    MH_EnableHook(MH_ALL_HOOKS);
    while (g_profile) {
        if (WaitForSingleObject(g_loading, 50) == WAIT_OBJECT_0) Profile(false);
        else if (Hotkey()) Profile(true);
    }
    return 0;
}
BOOL APIENTRY DllMain(HMODULE m, DWORD reason, LPVOID) {
    if (reason == DLL_PROCESS_ATTACH) {
        DisableThreadLibraryCalls(m);
        InitializeCriticalSection(&g_lock);
        g_loading = CreateEventW(nullptr, FALSE, FALSE, nullptr);
        wchar_t p[2048];
        DWORD n = GetModuleFileNameW(m, p, 2048);
        while (n && p[n - 1] != L'\\') --n;
        g_dir.assign(p, n);
        HANDLE t = CreateThread(nullptr, 0, Init, nullptr, 0, nullptr);
        if (t) CloseHandle(t);
    }
    return TRUE;
}
