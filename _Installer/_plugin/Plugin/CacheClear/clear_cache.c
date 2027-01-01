/* clear_cache.dll - deletes the Civ 5 cache, but only when
 * <game folder>\Assets\DLC\MP_MODSPACK or
 * Documents\My Games\Sid Meier's Civilization 5\MODS has changed since the last clear.
 * "Changed" = any file or folder added, removed or renamed, or any file
 * with a different size or modified time.
 * Delete clear_cache.state (next to the DLL) to force a clear. */
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <shlobj.h>
#include <stdio.h>
#include <stdarg.h>
#include <wchar.h>

#define CCH 1024
static wchar_t g_log[MAX_PATH], g_state[MAX_PATH];

static void Log(const wchar_t *fmt, ...)
{
    wchar_t w[1024]; char u[3100]; va_list ap; DWORD done; int n; HANDLE h;
    if (!g_log[0]) return;
    va_start(ap, fmt); _vsnwprintf(w, 1023, fmt, ap); va_end(ap); w[1023] = 0;
    n = WideCharToMultiByte(CP_UTF8, 0, w, -1, u, sizeof u - 2, 0, 0);
    if (n <= 1) return;
    u[n - 1] = '\r'; u[n] = '\n';
    h = CreateFileW(g_log, FILE_APPEND_DATA, FILE_SHARE_READ, 0, OPEN_ALWAYS, FILE_ATTRIBUTE_NORMAL, 0);
    if (h == INVALID_HANDLE_VALUE) return;
    WriteFile(h, u, n + 1, &done, 0);
    CloseHandle(h);
}

static int Join(wchar_t *out, const wchar_t *a, const wchar_t *b)
{
    int n = _snwprintf(out, CCH, L"%ls\\%ls", a, b);
    out[CCH - 1] = 0;
    return n >= 0 && n < CCH;
}

/* ---- folder signature ---- */
typedef struct { unsigned long long sum; unsigned files, dirs; } Sig;

static unsigned long long Fnv(unsigned long long h, const void *p, size_t n)
{
    const unsigned char *c = p;
    while (n--) { h ^= *c++; h *= 1099511628211ULL; }
    return h;
}

/* Returns 0 if anything could not be read. Order of enumeration does not matter. */
static int Scan(const wchar_t *dir, size_t rootLen, Sig *s)
{
    wchar_t pat[CCH], path[CCH], rel[CCH]; WIN32_FIND_DATAW fd; HANDLE f; int ok = 1;
    if (!Join(pat, dir, L"*")) return 0;
    f = FindFirstFileExW(pat, FindExInfoBasic, &fd, FindExSearchNameMatch, 0, FIND_FIRST_EX_LARGE_FETCH);
    if (f == INVALID_HANDLE_VALUE) return 0;
    do {
        unsigned long long h = 14695981039346656037ULL;
        int isDir = (fd.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY) != 0;
        if (!wcscmp(fd.cFileName, L".") || !wcscmp(fd.cFileName, L"..")) continue;
        if (!Join(path, dir, fd.cFileName)) { ok = 0; break; }
        wcscpy(rel, path + rootLen);
        CharLowerW(rel);
        h = Fnv(h, rel, wcslen(rel) * sizeof(wchar_t));
        h = Fnv(h, &isDir, sizeof isDir);
        if (isDir) {
            s->dirs++;
            if (!(fd.dwFileAttributes & FILE_ATTRIBUTE_REPARSE_POINT))
                ok = Scan(path, rootLen, s);
        } else {
            s->files++;
            h = Fnv(h, &fd.nFileSizeHigh, sizeof(DWORD));
            h = Fnv(h, &fd.nFileSizeLow, sizeof(DWORD));
            h = Fnv(h, &fd.ftLastWriteTime, sizeof fd.ftLastWriteTime);
        }
        s->sum += h;
    } while (ok && FindNextFileW(f, &fd));
    if (ok && GetLastError() != ERROR_NO_MORE_FILES) ok = 0;
    FindClose(f);
    return ok;
}

static int DocumentsPath(wchar_t *docs)
{
    wchar_t prof[MAX_PATH]; DWORD n;
    if (SUCCEEDED(SHGetFolderPathW(0, CSIDL_PERSONAL | CSIDL_FLAG_DONT_VERIFY, 0, 0, docs))) return 1;
    n = GetEnvironmentVariableW(L"USERPROFILE", prof, MAX_PATH);
    if (!n || n >= MAX_PATH) { Log(L"could not resolve Documents folder"); return 0; }
    return Join(docs, prof, L"Documents");
}

/* Writes a one-line description of a folder into out. */
static int FolderSig(const wchar_t *dir, const wchar_t *name, char *out, size_t cap)
{
    Sig s = {0, 0, 0}; DWORD a = GetFileAttributesW(dir); ULONGLONG t = GetTickCount64();
    if (a == INVALID_FILE_ATTRIBUTES) {
        DWORD e = GetLastError();
        if (e != ERROR_FILE_NOT_FOUND && e != ERROR_PATH_NOT_FOUND) return 0;
        Log(L"%ls not found at %ls", name, dir);
        snprintf(out, cap, "missing");
        return 1;
    }
    if (!Scan(dir, wcslen(dir), &s)) { Log(L"could not fully read %ls", dir); return 0; }
    snprintf(out, cap, "%u %u %08lx%08lx", s.files, s.dirs,
             (unsigned long)(s.sum >> 32), (unsigned long)s.sum);
    Log(L"checked %ls: %u files, %u folders in %u ms", name, s.files, s.dirs,
        (unsigned)(GetTickCount64() - t));
    return 1;
}

static int ModpackSig(char *out, size_t cap)
{
    wchar_t dir[CCH], *slash;
    DWORD n = GetModuleFileNameW(0, dir, CCH - 64);
    if (!n || n >= CCH - 64 || !(slash = wcsrchr(dir, L'\\'))) return 0;
    wcscpy(slash, L"\\Assets\\DLC\\MP_MODSPACK");
    return FolderSig(dir, L"MP_MODSPACK", out, cap);
}

static int ModsSig(char *out, size_t cap)
{
    wchar_t docs[CCH], dir[CCH];
    if (!DocumentsPath(docs) || !Join(dir, docs, L"My Games\\Sid Meier's Civilization 5\\MODS")) return 0;
    return FolderSig(dir, L"MODS", out, cap);
}

static int SameAsSaved(const char *sig)
{
    char buf[256] = {0}; DWORD got = 0;
    HANDLE h = CreateFileW(g_state, GENERIC_READ, FILE_SHARE_READ, 0, OPEN_EXISTING, 0, 0);
    if (h == INVALID_HANDLE_VALUE) return 0;
    ReadFile(h, buf, sizeof buf - 1, &got, 0);
    CloseHandle(h);
    return !strcmp(buf, sig);
}

static void Save(const char *sig)
{
    DWORD done;
    HANDLE h = CreateFileW(g_state, GENERIC_WRITE, 0, 0, CREATE_ALWAYS, FILE_ATTRIBUTE_NORMAL, 0);
    if (h == INVALID_HANDLE_VALUE) { Log(L"could not save state file"); return; }
    WriteFile(h, sig, (DWORD)strlen(sig), &done, 0);
    CloseHandle(h);
}

/* ---- cache deletion (same behaviour as before) ---- */
static int DeleteTree(const wchar_t *dir, int *files, int *fails)
{
    wchar_t pat[CCH], path[CCH]; WIN32_FIND_DATAW fd; HANDLE f;
    if (!Join(pat, dir, L"*")) return 0;
    f = FindFirstFileW(pat, &fd);
    if (f != INVALID_HANDLE_VALUE) {
        do {
            DWORD a = fd.dwFileAttributes;
            if (!wcscmp(fd.cFileName, L".") || !wcscmp(fd.cFileName, L"..")) continue;
            if (!Join(path, dir, fd.cFileName)) { ++*fails; continue; }
            if (a & FILE_ATTRIBUTE_READONLY) SetFileAttributesW(path, a & ~FILE_ATTRIBUTE_READONLY);
            if (!(a & FILE_ATTRIBUTE_DIRECTORY)) {
                if (DeleteFileW(path)) ++*files; else ++*fails;
            } else if (a & FILE_ATTRIBUTE_REPARSE_POINT) {
                if (!RemoveDirectoryW(path)) ++*fails;
            } else {
                DeleteTree(path, files, fails);
            }
        } while (FindNextFileW(f, &fd));
        FindClose(f);
    }
    if (!RemoveDirectoryW(dir)) { ++*fails; return 0; }
    return 1;
}

/* Returns 1 if there is no stale cache left. */
static int ClearCache(void)
{
    wchar_t docs[CCH], cache[CCH]; DWORD a; int files = 0, fails = 0, gone;
    if (!DocumentsPath(docs)) return 0;
    if (!Join(cache, docs, L"My Games\\Sid Meier's Civilization 5\\cache")) return 0;
    a = GetFileAttributesW(cache);
    if (a == INVALID_FILE_ATTRIBUTES) { Log(L"no cache folder at %ls, nothing to do", cache); return 1; }
    if (!(a & FILE_ATTRIBUTE_DIRECTORY)) { Log(L"%ls is not a folder, skipping", cache); return 0; }
    gone = DeleteTree(cache, &files, &fails);
    Log(L"deleted cache %ls: %ls (%d files removed, %d failures)", cache,
        gone ? L"folder removed" : L"folder NOT fully removed", files, fails);
    return gone && !fails;
}

__declspec(dllexport) void PluginInit(void)
{
    char pack[100], mods[100], sig[256];
    int okPack = ModpackSig(pack, sizeof pack);
    int okMods = ModsSig(mods, sizeof mods);
    int known = okPack && okMods;
    if (known) snprintf(sig, sizeof sig, "v2\n%s\n%s\n", pack, mods);
    if (known && SameAsSaved(sig)) { Log(L"no changes, cache kept"); return; }
    Log(known ? L"change detected (or first run), clearing cache"
              : L"cannot check folders, clearing cache to be safe");
    if (ClearCache() && known) Save(sig);
}

BOOL WINAPI DllMain(HINSTANCE inst, DWORD reason, LPVOID reserved)
{
    (void)reserved;
    if (reason == DLL_PROCESS_ATTACH) {
        wchar_t p[MAX_PATH]; DWORD n;
        DisableThreadLibraryCalls(inst);
        n = GetModuleFileNameW(inst, p, MAX_PATH);
        if (n >= 5 && n < MAX_PATH - 4) {
            wcscpy(p + n - 4, L".log"); wcscpy(g_log, p);
            wcscpy(p + n - 4, L".state"); wcscpy(g_state, p);
        }
    }
    return TRUE;
}
