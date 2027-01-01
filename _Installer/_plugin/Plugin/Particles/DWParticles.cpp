// DWParticles: a plugin loaded by msimg32.dll's Plugin-folder loader, which calls
// PluginInit(pluginFolder) once, right after loading this DLL.
// Adds DWFxClear(), DWFxSpawn(x, y, z, tag), DWFxRemove(tag) and DWFxUpkeep() to the
// game's Lua environments. tag is any whole number of 0 or more, such as a plot index.
// DWParticles.ini: Renew = seconds before a puff is replaced (0 = never),
// Overlap = seconds the old puff stays beside its replacement.
#include <windows.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdarg.h>

static char g_dir[MAX_PATH];
static HMODULE g_self;   // this DLL's own module handle, set in DllMain
static void Log(const char *fmt, ...) {
    char path[MAX_PATH + 32];
    snprintf(path, sizeof path, "%sDWParticles.log", g_dir);
    FILE *f = fopen(path, "a");
    if (!f) return;
    va_list a; va_start(a, fmt); vfprintf(f, fmt, a); va_end(a);
    fputc('\n', f); fclose(f);
}

// ---- game routines (preferred image base 0x400000; the exe uses ASLR) ----
static uintptr_t g_base;
#define GAME(va) (g_base + ((va) - 0x400000))
typedef void (__fastcall *CreateFn)(void *sys, void *edx, int *outHandle, void *params);   // 0x5A6150
typedef void (__fastcall *DestroyFn)(void *sys, void *edx, int handle, uint8_t *flag);     // 0x5A3B30
typedef void *(__fastcall *FindFn)(void *sys, void *edx, uint32_t id);                     // 0x5A60E0
typedef uint32_t (__fastcall *NameIdFn)(void *table, void *edx, const char *name);         // 0x481680

struct Params {               // what 0x5A6150 reads
    float m[16];              // +0x00 transform, translation in m[12..14]
    float scale;              // +0x40
    uint32_t id;              // +0x44
    uint32_t pad[6];
};

static bool Signatures() {
    static const struct { uint32_t va; uint8_t b[12]; } s[] = {
        {0x5A6150, {0x55,0x8B,0xEC,0x83,0xE4,0xF0,0x81,0xEC,0x84,0x01,0x00,0x00}},
        {0x5A3B30, {0x53,0x8B,0x5C,0x24,0x08,0x56,0x8B,0xF1,0x83,0xFB,0xFF,0x74}},
        {0x5A60E0, {0x83,0xEC,0x08,0x8B,0x44,0x24,0x0C,0x53,0x56,0x8B,0xF1,0x8B}},
        {0x481680, {0x83,0xEC,0x08,0x56,0x57,0x8B,0x7C,0x24,0x14,0x8B,0xF1,0x85}},
    };
    for (auto &e : s)
        if (memcmp((void *)GAME(e.va), e.b, 12)) return false;
    return true;
}

// ---- particle system limits (taken from ParticleKeep) ----
#define LIMIT_VA 0x59DC73      // push 128, three times
#define NEW_LIMIT 1024

// covers a particle system created after the plugin loads
static void PatchLimits() {
    static const uint8_t push128[] = {0x68,0x80,0x00,0x00,0x00};
    uint8_t *p = (uint8_t *)GAME(LIMIT_VA);
    for (int i = 0; i < 3; i++)
        if (memcmp(p + 5 * i, push128, 5)) { Log("limit code does not match; limits not patched"); return; }
    DWORD old;
    if (!VirtualProtect(p, 15, PAGE_EXECUTE_READWRITE, &old)) { Log("limit protect failed"); return; }
    for (int i = 0; i < 3; i++) *(uint32_t *)(p + 5 * i + 1) = NEW_LIMIT;
    VirtualProtect(p, 15, old, &old);
    FlushInstructionCache(GetCurrentProcess(), p, 15);
    Log("particle limits patched: 128 -> %d", NEW_LIMIT);
}

// raises the limits of an already created system, and logs them once per system
static void RaiseLive(void *sys) {
    static const uint32_t field[] = {0x17DEC, 0x17DF0, 0x17DF4};
    static void *told;
    for (int i = 0; i < 3; i++) {
        uint32_t *v = (uint32_t *)((uint8_t *)sys + field[i]);
        if (*v == 128) *v = NEW_LIMIT;
    }
    if (sys == told) return;
    told = sys;
    uint8_t *s = (uint8_t *)sys;
    Log("limits: effects %u, emitters %u, lit/model %u",
        *(uint32_t *)(s + 0x17DEC), *(uint32_t *)(s + 0x17DF0), *(uint32_t *)(s + 0x17DF4));
    uint8_t *r = *(uint8_t **)(s + 8);
    if (r) Log("renderer emitter capacity: %u", *(uint32_t *)(r + 0x28));
}

// ---- effects we own ----
// handle, def and pos identify the pool record; at is where Lua asked for it
struct Live { int handle; uint32_t def; float pos[3]; float at[3]; DWORD time; int tag; };
static Live g_live[8192];
static int g_count;
static Live g_old[8192];   // replaced puffs waiting to be destroyed; time = when
static int g_olds;
static void *g_owner;

static void *System() { return *(void **)GAME(0xC2E9E0); }

// address of a live pool record, or null
static uint8_t *Record(void *sys, int h) {
    uint8_t *pool = *(uint8_t **)((uint8_t *)sys + 0x17D88);
    if (!pool || h < 0 || (uint32_t)h >= *(uint32_t *)(pool + 0xC)) return 0;
    uint8_t *r = *(uint8_t **)(pool + 8) + h * 0x74;
    return (*(uint32_t *)(r + 4) & 0x80000000u) ? r : 0;
}

// false if the effect has ended or its slot now holds some other effect
static bool Alive(void *sys, const Live &l) {
    uint8_t *r = Record(sys, l.handle);
    return r && *(uint32_t *)(r + 0x68) == l.def && !memcmp(r + 0x44, l.pos, 12);
}

static bool Destroy(void *sys, const Live &l) {
    if (!Alive(sys, l)) return false;
    uint8_t flag = 0;
    ((DestroyFn)GAME(0x5A3B30))(sys, 0, l.handle, &flag);
    return true;
}

static void Clear() {
    void *sys = System();
    int removed = 0;
    if (sys && sys == g_owner) {
        for (int i = 0; i < g_count; i++) removed += Destroy(sys, g_live[i]);
        for (int i = 0; i < g_olds; i++) Destroy(sys, g_old[i]);
    }
    if (g_count) Log("cleared %d of %d", removed, g_count);
    g_count = g_olds = 0;
}

// destroys the puffs with this tag, including replaced ones still fading out
static int RemoveFrom(void *sys, Live *list, int &count, int tag) {
    int kept = 0, removed = 0;
    for (int i = 0; i < count; i++) {
        if (list[i].tag != tag) list[kept++] = list[i];
        else if (sys && sys == g_owner) removed += Destroy(sys, list[i]);
    }
    count = kept;
    return removed;
}

static void Remove(int tag) {
    void *sys = System();
    RemoveFrom(sys, g_live, g_count, tag);
    RemoveFrom(sys, g_old, g_olds, tag);
}

// a setting in milliseconds, given in the ini as whole seconds
static DWORD Millis(const char *key, int fallback) {
    char ini[MAX_PATH + 32];
    snprintf(ini, sizeof ini, "%sDWParticles.ini", g_dir);
    int v = (int)GetPrivateProfileIntA("DWParticles", key, fallback, ini);
    return v > 0 ? (DWORD)v * 1000 : 0;
}

static unsigned g_made, g_refused;   // spawn results since the last report

// why an effect was refused: how full the game's pool is, at most every 5 seconds
static void LogRefused(void *sys, int handle) {
    static DWORD last;
    g_refused++;
    DWORD now = GetTickCount();
    if (last && now - last < 5000) return;
    last = now;
    uint8_t *pool = *(uint8_t **)((uint8_t *)sys + 0x17D88);
    uint32_t size = pool ? *(uint32_t *)(pool + 0xC) : 0, used = 0;
    for (uint32_t i = 0; i < size; i++) used += Record(sys, (int)i) != 0;
    Log("refused: handle=%d, pool %u of %u in use, ours %d live + %d fading",
        handle, used, size, g_count, g_olds);

    // ours in the list that still exist, and pool records using our effect.
    // records far above alive + fading means puffs we lost track of
    int alive = 0;
    uint32_t same = 0;
    for (int i = 0; i < g_count; i++) alive += Alive(sys, g_live[i]);
    for (uint32_t i = 0; g_count && i < size; i++) {
        uint8_t *r = Record(sys, (int)i);
        same += r && *(uint32_t *)(r + 0x68) == g_live[0].def;
    }
    Log("  ours alive %d, records with our effect %u, since last report: %u made, %u refused",
        alive, same, g_made, g_refused);
    g_made = g_refused = 0;
}

// starts one effect and fills in l; leaves l alone on failure
static bool Create(float x, float y, float z, Live &l) {
    void *sys = System();
    if (!sys) return false;
    RaiseLive(sys);
    char ini[MAX_PATH + 32], name[128], num[32];
    snprintf(ini, sizeof ini, "%sDWParticles.ini", g_dir);
    GetPrivateProfileStringA("DWParticles", "Effect", "", name, sizeof name, ini);
    static char warned[128] = "?";
    uint32_t id = name[0] ? ((NameIdFn)GAME(0x481680))((void *)GAME(0x6027870), 0, name) : 0;
    uint8_t *def = id ? (uint8_t *)((FindFn)GAME(0x5A60E0))(sys, 0, id) : 0;
    if (!def) {
        if (strcmp(warned, name)) { strcpy(warned, name); Log("no visual effect named '%s'", name); }
        return false;
    }

    __attribute__((aligned(16))) Params p;
    memset(&p, 0, sizeof p);
    p.m[0] = p.m[5] = p.m[10] = p.m[15] = 1.0f;
    GetPrivateProfileStringA("DWParticles", "Height", "0", num, sizeof num, ini);
    p.m[12] = x; p.m[13] = y; p.m[14] = z + (float)atof(num);
    GetPrivateProfileStringA("DWParticles", "Scale", "1", num, sizeof num, ini);
    p.scale = (float)atof(num);
    p.id = id;

    // byte 0xBA is the definition's visibility mask; widen it only for this call
    uint8_t mask = def[0xBA];
    if (GetPrivateProfileIntA("DWParticles", "IgnoreFog", 1, ini)) def[0xBA] = 0xFF;
    int handle = -1;
    ((CreateFn)GAME(0x5A6150))(sys, 0, &handle, &p);
    def[0xBA] = mask;

    if (sys != g_owner) { g_count = g_olds = 0; g_owner = sys; }   // new game, old handles are dead
    uint8_t *r = handle == -1 ? 0 : Record(sys, handle);
    if (!r) { LogRefused(sys, handle); return false; }
    l.handle = handle;
    l.def = *(uint32_t *)(r + 0x68);
    memcpy(l.pos, r + 0x44, 12);
    l.at[0] = x; l.at[1] = y; l.at[2] = z;
    l.time = GetTickCount();
    g_made++;
    return true;
}

static bool Spawn(float x, float y, float z, int tag) {
    Live l;
    if (!Create(x, y, z, l)) return false;
    l.tag = tag;
    if (g_count < 8192) {
        // spread the first ages so the puffs are not all renewed together
        DWORD renew = Millis("Renew", 10);
        if (renew) l.time -= ((uint32_t)g_count * 2654435761u) % (renew + 1);
        g_live[g_count++] = l;
    }
    return true;
}

// called every frame from Lua; does its work four times a second
static void Upkeep() {
    static DWORD last;
    static int cursor;
    DWORD now = GetTickCount();
    if (now - last < 250) return;
    last = now;
    void *sys = System();
    if (!sys || sys != g_owner) return;
    RaiseLive(sys);

    for (int i = 0; i < g_olds; )
        if ((int32_t)(now - g_old[i].time) >= 0) {
            Destroy(sys, g_old[i]);
            g_old[i] = g_old[--g_olds];
        } else i++;

    if (!g_count) return;
    DWORD renew = Millis("Renew", 10), overlap = Millis("Overlap", 2);
    // only a few scheduled renewals per pass
    int budget = renew ? (int)((uint64_t)g_count * 500 / renew) + 1 : 0;
    int start = cursor % g_count;
    for (int n = 0; n < g_count; n++) {
        int i = (start + n) % g_count;
        Live &l = g_live[i];
        bool alive = Alive(sys, l);
        bool due = renew && budget > 0 && now - l.time >= renew;
        if (alive && !due) continue;
        Live next;
        if (!Create(l.at[0], l.at[1], l.at[2], next)) continue;   // retry next pass
        next.tag = l.tag;
        if (alive) {
            budget--;
            cursor = i + 1;
            if (overlap && g_olds < 8192) {
                g_old[g_olds] = l;
                g_old[g_olds++].time = now + overlap;
            } else Destroy(sys, l);
        }
        l = next;
    }
}

// ---- Lua 5.1 ----
typedef struct lua_State lua_State;
typedef int (*CFn)(lua_State *);
#define LUA(X) \
 X(int, lua_type, (lua_State *, int)) X(int, lua_checkstack, (lua_State *, int)) \
 X(void, lua_getfenv, (lua_State *, int)) X(void, lua_pushstring, (lua_State *, const char *)) \
 X(void, lua_pushcclosure, (lua_State *, CFn, int)) X(void, lua_pushboolean, (lua_State *, int)) \
 X(void, lua_rawget, (lua_State *, int)) X(void, lua_rawset, (lua_State *, int)) \
 X(void, lua_settop, (lua_State *, int)) X(double, lua_tonumber, (lua_State *, int))
#define DECL(r, n, a) static r (*n) a;
LUA(DECL)

static int l_clear(lua_State *) { Clear(); return 0; }
static int l_upkeep(lua_State *) { Upkeep(); return 0; }
static int l_spawn(lua_State *L) {
    int tag = lua_type(L, 4) == 3 ? (int)lua_tonumber(L, 4) : -1;   // 3 = number
    lua_pushboolean(L, Spawn((float)lua_tonumber(L, 1), (float)lua_tonumber(L, 2), (float)lua_tonumber(L, 3), tag));
    return 1;
}
static int l_remove(lua_State *L) {
    if (lua_type(L, 1) == 3) Remove((int)lua_tonumber(L, 1));
    return 0;
}

static void Register(lua_State *L, const char *name, CFn fn) {   // env table is at the top
    lua_pushstring(L, name);
    lua_rawget(L, -2);
    bool missing = lua_type(L, -1) == 0;
    lua_settop(L, -2);
    if (!missing) return;
    lua_pushstring(L, name);
    lua_pushcclosure(L, fn, 0);
    lua_rawset(L, -3);
}

// add our functions to the environment of the function about to run
static void Inject(lua_State *L, int nargs) {
    int f = -(nargs + 1);
    if (lua_type(L, f) != 6 || !lua_checkstack(L, 4)) return;
    lua_getfenv(L, f);
    if (lua_type(L, -1) == 5) {
        Register(L, "DWFxClear", l_clear);
        Register(L, "DWFxSpawn", l_spawn);
        Register(L, "DWFxRemove", l_remove);
        Register(L, "DWFxUpkeep", l_upkeep);
    }
    lua_settop(L, -2);
}

static int (*o_pcall)(lua_State *, int, int, int);
static void (*o_call)(lua_State *, int, int);
static int h_pcall(lua_State *L, int a, int r, int e) { Inject(L, a); return o_pcall(L, a, r, e); }
static void h_call(lua_State *L, int a, int r) { Inject(L, a); o_call(L, a, r); }

static bool Patch(const char *fn, void *hook, void **orig) {
    uint8_t *b = (uint8_t *)g_base;
    auto *nt = (IMAGE_NT_HEADERS32 *)(b + ((IMAGE_DOS_HEADER *)b)->e_lfanew);
    auto *d = (IMAGE_IMPORT_DESCRIPTOR *)(b + nt->OptionalHeader.DataDirectory[1].VirtualAddress);
    for (; d->Name; d++) {
        if (lstrcmpiA((char *)(b + d->Name), "lua51_Win32.dll") || !d->OriginalFirstThunk) continue;
        auto *n = (IMAGE_THUNK_DATA32 *)(b + d->OriginalFirstThunk);
        auto *t = (IMAGE_THUNK_DATA32 *)(b + d->FirstThunk);
        for (; n->u1.AddressOfData; n++, t++) {
            if (n->u1.Ordinal & IMAGE_ORDINAL_FLAG32) continue;
            if (strcmp((char *)((IMAGE_IMPORT_BY_NAME *)(b + n->u1.AddressOfData))->Name, fn)) continue;
            DWORD old;
            VirtualProtect(&t->u1.Function, 4, PAGE_READWRITE, &old);
            *orig = (void *)(uintptr_t)t->u1.Function;
            t->u1.Function = (DWORD)(uintptr_t)hook;
            VirtualProtect(&t->u1.Function, 4, old, &old);
            return true;
        }
    }
    return false;
}

BOOL WINAPI DllMain(HINSTANCE self, DWORD reason, LPVOID) {
    if (reason == DLL_PROCESS_ATTACH) {
        g_self = self;
        DisableThreadLibraryCalls(self);
        GetModuleFileNameA(g_self, g_dir, MAX_PATH);
        char *s = strrchr(g_dir, '\\'); if (s) s[1] = 0;
    }
    return TRUE;
}

// The real work, done on a worker thread instead of inside PluginInit: the loader
// calls PluginInit from inside its own DllMain, which runs nested inside the game's
// process-wide loader lock. Code that relies on another DLL (lua51_Win32.dll) having
// already finished its own init isn't safe to run there, so we wait until DllMain has
// returned and the lock is released before touching anything.
static DWORD WINAPI InitThread(LPVOID) {
    char exe[MAX_PATH];
    GetModuleFileNameA(0, exe, MAX_PATH);
    char *leaf = strrchr(exe, '\\');
    if (!leaf || lstrcmpiA(leaf + 1, "CivilizationV_DX11.exe")) return 0;
    g_base = (uintptr_t)GetModuleHandleA(0);
    if (!Signatures()) { Log("unknown exe build, plugin disabled"); return 0; }
    PatchLimits();

    HMODULE lua = NULL;
    for (int tries = 0; tries < 100 && !lua; tries++) {   // up to 10 s, 100 ms apart
        lua = GetModuleHandleA("lua51_Win32.dll");
        if (!lua) Sleep(100);
    }
    if (!lua) { Log("lua51_Win32.dll not loaded"); return 0; }
#define GET(r, n, a) n = (r (*) a)GetProcAddress(lua, #n); if (!n) return 0;
    LUA(GET)
    bool a = Patch("lua_pcall", (void *)h_pcall, (void **)&o_pcall);
    bool b = Patch("lua_call", (void *)h_call, (void **)&o_call);
    Log("loaded, hooks: pcall=%d call=%d", a, b);
    return 0;
}

// Called once by msimg32.dll's loader, right after LoadLibraryExW. __cdecl, matching
// the official example plugin; the argument's meaning isn't documented, so, like that
// example, this ignores it and gets its own paths from g_self instead. Called from
// inside the loader's own DllMain, so this does as little as possible and leaves the
// real work to InitThread.
extern "C" __declspec(dllexport) void __cdecl PluginInit(void *) {
    static LONG started;
    if (InterlockedExchange(&started, 1)) return;   // never run twice
    CreateThread(NULL, 0, InitThread, NULL, 0, NULL);
}
