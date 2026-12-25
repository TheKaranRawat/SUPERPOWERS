/* crash_guard: narrow guards for known CivilizationV_DX11.exe crashes.
   Guard 1: destroying a landmark visualizer slot that is already free.
   Unknown crashes are NOT caught; your existing crash handler still sees them. */
#include <windows.h>
#include <stdio.h>
#include <string.h>

#define RVA_RUN    0x1CA520   /* destroy(idx, arg2), run from the command queue  */
#define RVA_QUEUE  0x1CA8A0   /* Destroy(int *handle): requests a destroy        */
#define RVA_CREATE 0x1CB340   /* builds the visualizer for an allocated slot     */

#define HIST 16384            /* must be a power of two */
#define DEPTH 6

typedef struct {
    DWORD tick, thread, idx;
    char  op;                 /* C=create  Q=destroy requested  R=destroy run */
    DWORD stack[DEPTH];       /* EXE offsets of likely callers */
    char  name[48];
} Rec;

static Rec g_hist[HIST];
static volatile LONG g_next;
static CRITICAL_SECTION g_lock;
static char g_log[MAX_PATH], g_ini[MAX_PATH];
static BYTE *g_exe;
static DWORD g_textLo, g_textHi;
static int g_guard = 1, g_history = 1;
static LONG g_skips;

typedef void (__fastcall *run_t)(BYTE *, void *, DWORD, DWORD);
typedef void (__fastcall *queue_t)(BYTE *, void *, int *);
/* returns a success flag in AL; kept as DWORD so EAX passes through */
typedef DWORD (__fastcall *create_t)(BYTE *, void *, BYTE *, int *);
static run_t    o_run;
static queue_t  o_queue;
static create_t o_create;

/* Scan the stack for values that point just after a CALL in the EXE. */
static void callers(DWORD *out)
{
    volatile DWORD marker = 0;
    DWORD *p = (DWORD *)&marker;
    DWORD *top = (DWORD *)((NT_TIB *)NtCurrentTeb())->StackBase;
    int n = 0, i;
    memset(out, 0, DEPTH * sizeof *out);
    for (i = 0; i < 600 && p + i < top && n < DEPTH; i++) {
        DWORD v = p[i];
        BYTE *c;
        if (v < g_textLo + 8 || v >= g_textHi) continue;
        c = (BYTE *)v;
        if (c[-5] == 0xE8 || c[-2] == 0xFF || c[-3] == 0xFF || c[-6] == 0xFF)
            out[n++] = v - (DWORD)g_exe;
    }
}

static void record(char op, DWORD idx, const char *name)
{
    Rec *r = &g_hist[(DWORD)(InterlockedIncrement(&g_next) - 1) & (HIST - 1)];
    r->tick = GetTickCount();
    r->thread = GetCurrentThreadId();
    r->idx = idx;
    r->op = op;
    callers(r->stack);
    r->name[0] = 0;
    if (name) { strncpy(r->name, name, sizeof r->name - 1); r->name[sizeof r->name - 1] = 0; }
}

static void print_rec(FILE *f, const Rec *r)
{
    int i;
    fprintf(f, "  %c slot %lu tick %lu thread %lu", r->op, (unsigned long)r->idx,
            (unsigned long)r->tick, (unsigned long)r->thread);
    if (r->name[0]) fprintf(f, " [%s]", r->name);
    fprintf(f, " via");
    for (i = 0; i < DEPTH && r->stack[i]; i++) fprintf(f, " +0x%lX", (unsigned long)r->stack[i]);
    fputc('\n', f);
}

static void report(DWORD idx)
{
    FILE *f;
    LONG end = g_next, start = end > HIST ? end - HIST : 0, i;
    LONG n = InterlockedIncrement(&g_skips);

    EnterCriticalSection(&g_lock);
    f = fopen(g_log, "a");
    if (f) {
        SYSTEMTIME t;
        GetLocalTime(&t);
        fprintf(f, "%04d-%02d-%02d %02d:%02d:%02d skipped destroy of free slot %lu (skip #%ld)\n",
                t.wYear, t.wMonth, t.wDay, t.wHour, t.wMinute, t.wSecond,
                (unsigned long)idx, (long)n);
        if (g_history && n <= 20) {
            fprintf(f, " history of this slot (oldest first):\n");
            for (i = start; i < end; i++)
                if (g_hist[i & (HIST - 1)].idx == idx) print_rec(f, &g_hist[i & (HIST - 1)]);
            fprintf(f, " last 20 events:\n");
            for (i = end - start > 20 ? end - 20 : start; i < end; i++)
                print_rec(f, &g_hist[i & (HIST - 1)]);
        }
        fclose(f);
    }
    LeaveCriticalSection(&g_lock);
}

static void __fastcall h_run(BYTE *self, void *edx, DWORD idx, DWORD arg2)
{
    BYTE *list = self + 0xB18;
    BYTE *entries = *(BYTE **)(list + 8);
    DWORD cap = *(DWORD *)(list + 0x10);
    int isFree = idx >= cap || !(*(DWORD *)(entries + idx * 0x4B0 + 4) & 0x80000000u);

    if (g_history) record('R', idx, NULL);
    if (isFree && g_guard) { report(idx); return; }
    o_run(self, edx, idx, arg2);
}

static void __fastcall h_queue(BYTE *self, void *edx, int *handle)
{
    if (handle && *handle != -1) record('Q', (DWORD)*handle, NULL);
    o_queue(self, edx, handle);
}

static DWORD __fastcall h_create(BYTE *self, void *edx, BYTE *desc, int *handle)
{
    if (handle && desc) {
        DWORD type = *(DWORD *)(desc + 0x20);
        const char *name = NULL;
        if (type < *(DWORD *)(self + 0xC08))
            name = (const char *)(*(BYTE **)(self + 0xB58) + type * 0x1800 + 0x15C0);
        record('C', (DWORD)*handle, name);
    }
    return o_create(self, edx, desc, handle);
}

typedef struct { DWORD rva; int sigLen, copy; BYTE sig[11]; } Site;
static const Site S_RUN    = { RVA_RUN,    11, 5, {0x83,0xEC,0x08,0x53,0x55,0x56,0x57,0x8B,0x7C,0x24,0x1C} };
static const Site S_QUEUE  = { RVA_QUEUE,  11, 8, {0x83,0xEC,0x08,0x56,0x8B,0x74,0x24,0x10,0x8B,0x06,0x83} };
static const Site S_CREATE = { RVA_CREATE, 11, 6, {0x81,0xEC,0x4C,0x01,0x00,0x00,0x53,0x8B,0x9C,0x24,0x54} };

static int matches(const Site *s)
{
    BYTE *t = g_exe + s->rva;
    return !IsBadReadPtr(t, s->sigLen) && memcmp(t, s->sig, s->sigLen) == 0;
}

static int hook(const Site *s, void *detour, void **original)
{
    BYTE *t = g_exe + s->rva, *tr;
    DWORD old;
    tr = (BYTE *)VirtualAlloc(NULL, 32, MEM_COMMIT | MEM_RESERVE, PAGE_EXECUTE_READWRITE);
    if (!tr) return 0;
    memcpy(tr, t, s->copy);
    tr[s->copy] = 0xE9;
    *(DWORD *)(tr + s->copy + 1) = (DWORD)((t + s->copy) - (tr + s->copy + 5));
    *original = tr;
    if (!VirtualProtect(t, s->copy, PAGE_EXECUTE_READWRITE, &old)) return 0;
    t[0] = 0xE9;
    *(DWORD *)(t + 1) = (DWORD)((BYTE *)detour - (t + 5));
    memset(t + 5, 0x90, s->copy - 5);
    VirtualProtect(t, s->copy, old, &old);
    FlushInstructionCache(GetCurrentProcess(), t, s->copy);
    return 1;
}

static void note(const char *msg)
{
    FILE *f = fopen(g_log, "a");
    if (f) { fprintf(f, "%s\n", msg); fclose(f); }
}

static void install(HMODULE me)
{
    IMAGE_NT_HEADERS *nt;
    IMAGE_SECTION_HEADER *sec;
    char *dot;

    GetModuleFileNameA(me, g_log, MAX_PATH);
    dot = strrchr(g_log, '.');
    if (!dot || dot - g_log > MAX_PATH - 5) return;
    strcpy(g_ini, g_log);
    strcpy(g_ini + (dot - g_log), ".ini");
    strcpy(dot, ".log");

    g_guard = GetPrivateProfileIntA("guards", "landmark_double_destroy", 1, g_ini);
    g_history = GetPrivateProfileIntA("log", "history", 1, g_ini);
    if (!g_guard && !g_history) return;

    g_exe = (BYTE *)GetModuleHandleA(NULL);
    nt = (IMAGE_NT_HEADERS *)(g_exe + ((IMAGE_DOS_HEADER *)g_exe)->e_lfanew);
    sec = IMAGE_FIRST_SECTION(nt);    /* .text is the first section */
    g_textLo = (DWORD)g_exe + sec->VirtualAddress;
    g_textHi = g_textLo + sec->Misc.VirtualSize;

    if (!matches(&S_RUN) || !matches(&S_QUEUE) || !matches(&S_CREATE)) {
        note("crash_guard: EXE does not match (or already hooked); nothing installed");
        return;
    }
    InitializeCriticalSection(&g_lock);

    GetModuleHandleExA(GET_MODULE_HANDLE_EX_FLAG_PIN | GET_MODULE_HANDLE_EX_FLAG_FROM_ADDRESS,
                       (LPCSTR)h_run, &me);

    if (!hook(&S_RUN, (void *)h_run, (void **)&o_run)) return;
    if (g_history) {
        hook(&S_QUEUE, (void *)h_queue, (void **)&o_queue);
        hook(&S_CREATE, (void *)h_create, (void **)&o_create);
    }
    note("crash_guard: installed");
}

BOOL WINAPI DllMain(HINSTANCE inst, DWORD reason, LPVOID reserved)
{
    (void)reserved;
    if (reason == DLL_PROCESS_ATTACH) {
        DisableThreadLibraryCalls(inst);
        install(inst);
    }
    return TRUE;
}
