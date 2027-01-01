// TurnPing v6 - event sounds for Civ V, audible even when the game is minimised.
//
// * Any line in Lua.log containing  CIV_TURN_<NAME>  triggers the sound defined for
//   that exact token in the [SOUND] section of turnping.ini.
// * Sounds can be .wav or .mp3 (mp3 and non-16-bit wavs decode via Windows Media Foundation).
// * Each [SOUND] entry can be switched on/off in the [ENABLED] section (live), and
//   enabled=0 under [turnping] mutes everything.
// * Every sound gets a short fade-in and fade-out (fade_in_ms / fade_out_ms) so nothing clicks or cuts off abruptly.
//   The [FADE] section can override both per sound, in seconds.
// * Pings overlap (one waveOut stream each), volume is software-scaled,
//   and turnping.ini / the sound files are reloaded live when they change.
//
// Loaded by the msimg32 proxy loader, which calls PluginInit(folder).
//
// Build (32-bit!):
//   i686-w64-mingw32-gcc -shared -O2 -s -o TurnPing.dll turnping.c -static-libgcc -lshell32 -lole32 -lmfuuid -luuid

#define COBJMACROS
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <mmsystem.h>
#include <shlobj.h>
#include <objbase.h>
#include <mfapi.h>
#include <mfidl.h>
#include <mfreadwrite.h>
#include <stdio.h>
#include <stdarg.h>
#include <string.h>
#include <stdlib.h>
#include <ctype.h>
#include <wchar.h>

#define MAX_ACTIVE_PLAYS 24
#define MAX_SOUNDS       64
#define MAX_PCM_BYTES    (64u * 1024 * 1024)
#define TOKEN_PREFIX     "CIV_TURN_"

// ---------------------------------------------------------------- globals / logging
static wchar_t g_folder[MAX_PATH];
static wchar_t g_ini[MAX_PATH];
static wchar_t g_dbg[MAX_PATH];

static void dbg(const char *fmt, ...) {
    FILE *f = _wfopen(g_dbg, L"a");
    if (!f) return;
    SYSTEMTIME t; GetLocalTime(&t);
    fprintf(f, "[%02d:%02d:%02d] ", t.wHour, t.wMinute, t.wSecond);
    va_list ap; va_start(ap, fmt); vfprintf(f, fmt, ap); va_end(ap);
    fputc('\n', f); fclose(f);
}

static int clampi(int v, int lo, int hi) { return v < lo ? lo : (v > hi ? hi : v); }
static int ft_eq(FILETIME a, FILETIME b) { return a.dwLowDateTime == b.dwLowDateTime && a.dwHighDateTime == b.dwHighDateTime; }

static int get_mtime(const wchar_t *p, FILETIME *ft) {
    WIN32_FILE_ATTRIBUTE_DATA d;
    if (!GetFileAttributesExW(p, GetFileExInfoStandard, &d)) { ft->dwHighDateTime = ft->dwLowDateTime = 0; return 0; }
    *ft = d.ftLastWriteTime; return 1;
}

static int ends_with_ci(const wchar_t *s, const wchar_t *suffix) {
    size_t a = wcslen(s), b = wcslen(suffix);
    return a >= b && _wcsicmp(s + a - b, suffix) == 0;
}

static wchar_t *wtrim(wchar_t *s) {
    while (*s == L' ' || *s == L'\t') s++;
    size_t n = wcslen(s);
    while (n && (s[n-1] == L' ' || s[n-1] == L'\t' || s[n-1] == L'\r' || s[n-1] == L'\n')) s[--n] = 0;
    return s;
}

// ---------------------------------------------------------------- config
typedef struct {
    wchar_t luaLog[MAX_PATH];
    int     enabledAll;      // master switch
    int     onlyUnfocused;
    int     volFocused;      // percent, 0..200
    int     volUnfocused;    // percent, 0..200
    int     fadeInMs;        // 0..5000
    int     fadeOutMs;       // 0..5000
    DWORD   cooldownMs;      // per sound name
} Config;

static Config g_cfg;

typedef struct {
    char    key[96];         // e.g. CIV_TURN_NUKE
    wchar_t file[MAX_PATH];  // resolved path
    int     vol;             // per-sound multiplier, percent (default 100)
    int     enabled;         // from [ENABLED]; default on
    int     fadeInMs;        // from [FADE]; -1 = use the global value
    int     fadeOutMs;       // from [FADE]; -1 = use the global value
    DWORD   last;            // tick of last play
    int     played;
    int     warnedMissing;
} SoundDef;

static SoundDef g_defs[MAX_SOUNDS];
static int      g_defCount;

static void read_config(Config *c) {
    wchar_t tmp[MAX_PATH];
    c->enabledAll    = GetPrivateProfileIntW(L"turnping", L"enabled", 1, g_ini);
    c->onlyUnfocused = GetPrivateProfileIntW(L"turnping", L"only_when_unfocused", 0, g_ini);
    c->volFocused    = clampi(GetPrivateProfileIntW(L"turnping", L"volume_focused",   100, g_ini), 0, 200);
    c->volUnfocused  = clampi(GetPrivateProfileIntW(L"turnping", L"volume_unfocused", 100, g_ini), 0, 200);
    c->fadeInMs      = clampi(GetPrivateProfileIntW(L"turnping", L"fade_in_ms",  20,  g_ini), 0, 5000);
    c->fadeOutMs     = clampi(GetPrivateProfileIntW(L"turnping", L"fade_out_ms", 120, g_ini), 0, 5000);
    c->cooldownMs    = (DWORD)clampi(GetPrivateProfileIntW(L"turnping", L"cooldown_ms", 1500, g_ini), 0, 3600000);

    GetPrivateProfileStringW(L"turnping", L"lua_log", L"", tmp, MAX_PATH, g_ini);
    if (tmp[0]) lstrcpyW(c->luaLog, tmp);
    else {
        wchar_t docs[MAX_PATH];
        c->luaLog[0] = 0;
        if (SUCCEEDED(SHGetFolderPathW(NULL, CSIDL_PERSONAL, NULL, 0, docs))) {
            lstrcpyW(c->luaLog, docs);
            lstrcatW(c->luaLog, L"\\My Games\\Sid Meier's Civilization 5\\Logs\\Lua.log");
        }
    }
}

static void resolve_path(wchar_t *out, const wchar_t *name) {
    if (wcschr(name, L':') || name[0] == L'\\') lstrcpyW(out, name);
    else { lstrcpyW(out, g_folder); lstrcatW(out, name); }
}

static SoundDef *find_def(const char *key) {
    for (int i = 0; i < g_defCount; i++) if (lstrcmpiA(g_defs[i].key, key) == 0) return &g_defs[i];
    return NULL;
}

static int parse_enabled(const wchar_t *v) {
    return !(_wcsicmp(v, L"0") == 0 || _wcsicmp(v, L"off") == 0 || _wcsicmp(v, L"false") == 0 ||
             _wcsicmp(v, L"no") == 0 || _wcsicmp(v, L"disabled") == 0);
}

// "1.5" seconds -> 1500 ms (0..60 s). Empty or invalid -> -1 (use the global value).
// Parsed by hand so the result never depends on the process locale.
static int parse_seconds(const wchar_t *s) {
    int ms = 0, scale = 100, digits = 0, dot = 0;
    for (; *s; s++) {
        if (*s == L'.' && !dot) { dot = 1; continue; }
        if (*s < L'0' || *s > L'9') return -1;
        int v = *s - L'0';
        digits = 1;
        if (!dot) { ms = ms * 10 + v * 1000; if (ms > 60000) ms = 60000; }
        else { ms += v * scale; scale /= 10; }
    }
    return digits ? clampi(ms, 0, 60000) : -1;
}

// Rebuild the key -> file table from the [SOUND] section, then apply [ENABLED].
//   CIV_TURN_NUKE = nuke.mp3
//   CIV_TURN_CITY_LOST = lost.wav, 80      (optional per-sound volume %)
static void rebuild_defs(void) {
    static wchar_t sec[32768];
    SoundDef old[MAX_SOUNDS]; int oldCount = g_defCount;
    memcpy(old, g_defs, sizeof(SoundDef) * oldCount);
    g_defCount = 0;

    DWORD n = GetPrivateProfileSectionW(L"SOUND", sec, 32768, g_ini);
    (void)n;
    for (wchar_t *p = sec, *next; *p; p = next) {
        next = p + wcslen(p) + 1;
        if (*p == L';' || *p == L'#') continue;
        wchar_t *eq = wcschr(p, L'=');
        if (!eq) continue;
        *eq = 0;
        wchar_t *k = wtrim(p), *v = wtrim(eq + 1);
        if (!*k || !*v || g_defCount >= MAX_SOUNDS) continue;

        int vol = 100;
        wchar_t *comma = wcsrchr(v, L',');
        if (comma) {
            wchar_t *r = comma + 1; int digits = 1;
            while (*r == L' ') r++;
            if (!*r) digits = 0;
            for (wchar_t *q = r; *q; q++) if (*q < L'0' || *q > L'9') digits = 0;
            if (digits) { vol = clampi(_wtoi(r), 0, 400); *comma = 0; v = wtrim(v); }
        }
        SoundDef *d = &g_defs[g_defCount++];
        memset(d, 0, sizeof *d);
        d->enabled = 1;
        d->fadeInMs = d->fadeOutMs = -1;
        WideCharToMultiByte(CP_ACP, 0, k, -1, d->key, sizeof d->key, NULL, NULL);
        resolve_path(d->file, v);
        d->vol = vol;
    }

    // Backward compatibility: plain  sound=  under [turnping] drives CIV_TURN_READY.
    if (!find_def("CIV_TURN_READY") && g_defCount < MAX_SOUNDS) {
        wchar_t name[MAX_PATH];
        GetPrivateProfileStringW(L"turnping", L"sound", L"ping.wav", name, MAX_PATH, g_ini);
        SoundDef *d = &g_defs[g_defCount++];
        memset(d, 0, sizeof *d);
        d->enabled = 1;
        d->fadeInMs = d->fadeOutMs = -1;
        lstrcpyA(d->key, "CIV_TURN_READY");
        resolve_path(d->file, name);
        d->vol = 100;
    }

    // [ENABLED]: NAME = 1/0 (also on/off, true/false, yes/no). Missing entries stay enabled.
    GetPrivateProfileSectionW(L"ENABLED", sec, 32768, g_ini);
    for (wchar_t *p = sec, *next; *p; p = next) {
        next = p + wcslen(p) + 1;
        if (*p == L';' || *p == L'#') continue;
        wchar_t *eq = wcschr(p, L'=');
        if (!eq) continue;
        *eq = 0;
        wchar_t *k = wtrim(p), *v = wtrim(eq + 1);
        char key[96];
        WideCharToMultiByte(CP_ACP, 0, k, -1, key, sizeof key, NULL, NULL);
        SoundDef *d = find_def(key);
        if (d) d->enabled = parse_enabled(v);
    }

    // [FADE]: NAME = fade_in, fade_out  (seconds). A blank value keeps the global one.
    GetPrivateProfileSectionW(L"FADE", sec, 32768, g_ini);
    for (wchar_t *p = sec, *next; *p; p = next) {
        next = p + wcslen(p) + 1;
        if (*p == L';' || *p == L'#') continue;
        wchar_t *eq = wcschr(p, L'=');
        if (!eq) continue;
        *eq = 0;
        wchar_t *k = wtrim(p), *v = wtrim(eq + 1);
        char key[96];
        WideCharToMultiByte(CP_ACP, 0, k, -1, key, sizeof key, NULL, NULL);
        SoundDef *d = find_def(key);
        if (!d) continue;
        wchar_t *comma = wcschr(v, L',');
        if (comma) { *comma = 0; d->fadeOutMs = parse_seconds(wtrim(comma + 1)); }
        d->fadeInMs = parse_seconds(wtrim(v));
    }

    // carry over cooldown/warning state for unchanged keys
    for (int i = 0; i < g_defCount; i++)
        for (int j = 0; j < oldCount; j++)
            if (lstrcmpiA(g_defs[i].key, old[j].key) == 0) {
                g_defs[i].last = old[j].last; g_defs[i].played = old[j].played;
                if (_wcsicmp(g_defs[i].file, old[j].file) == 0) g_defs[i].warnedMissing = old[j].warnedMissing;
            }
}

// ---------------------------------------------------------------- winmm (dynamic)
typedef MMRESULT (WINAPI *waveOutOpen_t)(LPHWAVEOUT, UINT, LPCWAVEFORMATEX, DWORD_PTR, DWORD_PTR, DWORD);
typedef MMRESULT (WINAPI *waveOutHdr_t)(HWAVEOUT, LPWAVEHDR, UINT);
typedef MMRESULT (WINAPI *waveOutClose_t)(HWAVEOUT);
typedef MMRESULT (WINAPI *waveOutReset_t)(HWAVEOUT);

static waveOutOpen_t  pOpen;
static waveOutHdr_t   pPrepare, pUnprepare, pWrite;
static waveOutClose_t pClose;
static waveOutReset_t pReset;

// ---------------------------------------------------------------- Media Foundation (dynamic)
typedef HRESULT (WINAPI *MFStartup_t)(ULONG, DWORD);
typedef HRESULT (WINAPI *MFCreateMediaType_t)(IMFMediaType **);
typedef HRESULT (WINAPI *MFCreateWaveFormatExFromMFMediaType_t)(IMFMediaType *, WAVEFORMATEX **, UINT32 *, UINT32);
typedef HRESULT (WINAPI *MFCreateSourceReaderFromURL_t)(LPCWSTR, IMFAttributes *, IMFSourceReader **);

static MFStartup_t pMFStartup;
static MFCreateMediaType_t pMFCreateMediaType;
static MFCreateWaveFormatExFromMFMediaType_t pMFCreateWaveFormatEx;
static MFCreateSourceReaderFromURL_t pMFCreateSourceReader;

static int mf_init(void) {
    static int state = 0;   // 0 untried, 1 ok, -1 failed
    if (state) return state > 0;
    HMODULE a = LoadLibraryW(L"mfplat.dll");
    HMODULE b = LoadLibraryW(L"mfreadwrite.dll");
    if (a && b) {
        pMFStartup            = (MFStartup_t)GetProcAddress(a, "MFStartup");
        pMFCreateMediaType    = (MFCreateMediaType_t)GetProcAddress(a, "MFCreateMediaType");
        pMFCreateWaveFormatEx = (MFCreateWaveFormatExFromMFMediaType_t)GetProcAddress(a, "MFCreateWaveFormatExFromMFMediaType");
        pMFCreateSourceReader = (MFCreateSourceReaderFromURL_t)GetProcAddress(b, "MFCreateSourceReaderFromURL");
    }
    if (pMFStartup && pMFCreateMediaType && pMFCreateWaveFormatEx && pMFCreateSourceReader &&
        SUCCEEDED(pMFStartup(MF_VERSION, 1 /*MFSTARTUP_LITE*/))) state = 1;
    else { state = -1; dbg("Media Foundation unavailable (mp3 needs it; Windows N editions lack it)"); }
    return state > 0;
}

// ---------------------------------------------------------------- decoded sound
typedef struct {
    WAVEFORMATEX fmt;
    BYTE  *pcm;        // 16-bit PCM samples
    DWORD  bytes;
    int    ok;
    FILETIME mtime;
    wchar_t path[MAX_PATH];
    int    used;       // mark/sweep during table rebuilds
} Wav;

static Wav g_cache[MAX_SOUNDS];

static void wav_free(Wav *w) { free(w->pcm); memset(w, 0, sizeof *w); }

// Fast path: parse a 16-bit PCM wav ourselves.
static int wav_parse_pcm16(Wav *w, const wchar_t *path) {
    HANDLE h = CreateFileW(path, GENERIC_READ, FILE_SHARE_READ | FILE_SHARE_WRITE, NULL,
                           OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, NULL);
    if (h == INVALID_HANDLE_VALUE) return 0;
    DWORD size = GetFileSize(h, NULL), got = 0;
    if (size < 44 || size > MAX_PCM_BYTES) { CloseHandle(h); return 0; }
    BYTE *buf = (BYTE *)malloc(size);
    if (!buf || !ReadFile(h, buf, size, &got, NULL) || got != size) { CloseHandle(h); free(buf); return 0; }
    CloseHandle(h);

    int haveFmt = 0; const BYTE *data = NULL; DWORD dataLen = 0;
    WAVEFORMATEX fmt; memset(&fmt, 0, sizeof fmt);
    if (memcmp(buf, "RIFF", 4) == 0 && memcmp(buf + 8, "WAVE", 4) == 0) {
        DWORD p = 12;
        while (p + 8 <= size) {
            DWORD len = *(DWORD *)(buf + p + 4);
            const BYTE *body = buf + p + 8;
            if (len > size - p - 8) len = size - p - 8;
            if (memcmp(buf + p, "fmt ", 4) == 0 && len >= 16) { memcpy(&fmt, body, 16); haveFmt = 1; }
            else if (memcmp(buf + p, "data", 4) == 0) { data = body; dataLen = len; }
            p += 8 + len + (len & 1);
        }
    }
    int ok = haveFmt && data && (fmt.wFormatTag == WAVE_FORMAT_PCM || fmt.wFormatTag == 0xFFFE) &&
             fmt.wBitsPerSample == 16 && fmt.nChannels >= 1 && fmt.nChannels <= 2;
    if (ok) {
        fmt.wFormatTag = WAVE_FORMAT_PCM;
        fmt.nBlockAlign = (WORD)(fmt.nChannels * 2);
        fmt.nAvgBytesPerSec = fmt.nSamplesPerSec * fmt.nBlockAlign;
        fmt.cbSize = 0;
        dataLen -= dataLen % fmt.nBlockAlign;
        w->pcm = (BYTE *)malloc(dataLen ? dataLen : 1);
        if (w->pcm) { memcpy(w->pcm, data, dataLen); w->bytes = dataLen; w->fmt = fmt; w->ok = 1; }
        else ok = 0;
    }
    free(buf);
    return ok;
}

// Decode mp3 (or any other format Windows can read) to 16-bit PCM.
static int mf_decode(Wav *w, const wchar_t *path) {
    if (!mf_init()) return 0;
    IMFSourceReader *rd = NULL;
    IMFMediaType *mt = NULL, *cur = NULL;
    WAVEFORMATEX *wfx = NULL; UINT32 cb = 0;
    BYTE *out = NULL; DWORD used = 0, cap = 0;
    int ok = 0;
    const DWORD AUDIO = 0xFFFFFFFD;   // MF_SOURCE_READER_FIRST_AUDIO_STREAM

    if (FAILED(pMFCreateSourceReader(path, NULL, &rd))) return 0;
    if (FAILED(pMFCreateMediaType(&mt))) goto done;
    IMFMediaType_SetGUID(mt, &MF_MT_MAJOR_TYPE, &MFMediaType_Audio);
    IMFMediaType_SetGUID(mt, &MF_MT_SUBTYPE, &MFAudioFormat_PCM);
    IMFMediaType_SetUINT32(mt, &MF_MT_AUDIO_BITS_PER_SAMPLE, 16);
    if (FAILED(IMFSourceReader_SetCurrentMediaType(rd, AUDIO, NULL, mt))) goto done;
    if (FAILED(IMFSourceReader_GetCurrentMediaType(rd, AUDIO, &cur))) goto done;
    if (FAILED(pMFCreateWaveFormatEx(cur, &wfx, &cb, 0)) || !wfx) goto done;
    if (wfx->wBitsPerSample != 16 || wfx->nChannels < 1 || wfx->nChannels > 2) goto done;

    w->fmt = *wfx;
    w->fmt.wFormatTag = WAVE_FORMAT_PCM;
    w->fmt.nBlockAlign = (WORD)(w->fmt.nChannels * 2);
    w->fmt.nAvgBytesPerSec = w->fmt.nSamplesPerSec * w->fmt.nBlockAlign;
    w->fmt.cbSize = 0;

    for (;;) {
        DWORD si = 0, fl = 0; LONGLONG ts = 0; IMFSample *s = NULL;
        if (FAILED(IMFSourceReader_ReadSample(rd, AUDIO, 0, &si, &fl, &ts, &s))) break;
        if (s) {
            IMFMediaBuffer *b = NULL;
            if (SUCCEEDED(IMFSample_ConvertToContiguousBuffer(s, &b))) {
                BYTE *p = NULL; DWORD ml = 0, cl = 0;
                if (SUCCEEDED(IMFMediaBuffer_Lock(b, &p, &ml, &cl))) {
                    if (used + cl > cap) {
                        DWORD ncap = cap ? cap * 2 : 1u << 20;
                        while (ncap < used + cl) ncap *= 2;
                        BYTE *no = (BYTE *)realloc(out, ncap);
                        if (no) { out = no; cap = ncap; }
                    }
                    if (used + cl <= cap) { memcpy(out + used, p, cl); used += cl; }
                    IMFMediaBuffer_Unlock(b);
                }
                IMFMediaBuffer_Release(b);
            }
            IMFSample_Release(s);
        }
        if (fl & (MF_SOURCE_READERF_ENDOFSTREAM | MF_SOURCE_READERF_ERROR)) break;
        if (used > MAX_PCM_BYTES) break;
    }
    used -= used % w->fmt.nBlockAlign;
    if (used && out) { w->pcm = out; w->bytes = used; w->ok = 1; ok = 1; out = NULL; }

done:
    if (wfx) CoTaskMemFree(wfx);
    if (cur) IMFMediaType_Release(cur);
    if (mt)  IMFMediaType_Release(mt);
    if (rd)  IMFSourceReader_Release(rd);
    free(out);
    return ok;
}

static void wav_load(Wav *w, const wchar_t *path) {
    int wasUsed = w->used;
    wav_free(w);
    lstrcpyW(w->path, path);
    w->used = wasUsed;
    get_mtime(path, &w->mtime);

    if (GetFileAttributesW(path) == INVALID_FILE_ATTRIBUTES) { dbg("sound file not found: %ls", path); return; }
    if (ends_with_ci(path, L".wav") && wav_parse_pcm16(w, path)) {
        dbg("loaded %ls (wav, %lu Hz, %u ch)", path, w->fmt.nSamplesPerSec, w->fmt.nChannels);
        return;
    }
    if (mf_decode(w, path)) {
        dbg("loaded %ls (decoded, %lu Hz, %u ch, %.1f s)", path, w->fmt.nSamplesPerSec, w->fmt.nChannels,
            (double)w->bytes / w->fmt.nAvgBytesPerSec);
        return;
    }
    dbg("WARNING: could not decode %ls", path);
}

static Wav *cache_find(const wchar_t *path) {
    for (int i = 0; i < MAX_SOUNDS; i++)
        if (g_cache[i].path[0] && _wcsicmp(g_cache[i].path, path) == 0) return &g_cache[i];
    return NULL;
}

static void cache_acquire(const wchar_t *path) {
    Wav *w = cache_find(path);
    if (!w) {
        for (int i = 0; i < MAX_SOUNDS; i++) if (!g_cache[i].path[0]) { w = &g_cache[i]; break; }
        if (!w) { dbg("sound cache full"); return; }
        wav_load(w, path);
    }
    w->used = 1;
}

// Make the cache match the current [SOUND] table (load new files, drop unused ones).
static void cache_sync(void) {
    for (int i = 0; i < MAX_SOUNDS; i++) g_cache[i].used = 0;
    for (int i = 0; i < g_defCount; i++) if (g_defs[i].enabled) cache_acquire(g_defs[i].file);
    for (int i = 0; i < MAX_SOUNDS; i++) if (g_cache[i].path[0] && !g_cache[i].used) wav_free(&g_cache[i]);
}

static void cache_check_files(void) {
    for (int i = 0; i < MAX_SOUNDS; i++) {
        Wav *w = &g_cache[i];
        if (!w->path[0]) continue;
        FILETIME t; get_mtime(w->path, &t);
        if (!ft_eq(t, w->mtime)) {
            Sleep(100);                      // let a writer finish
            wchar_t p[MAX_PATH]; lstrcpyW(p, w->path);
            wav_load(w, p);
        }
    }
}

// ---------------------------------------------------------------- playback (overlapping)
typedef struct Play {
    HWAVEOUT h;
    WAVEHDR  hdr;
    BYTE    *data;
    struct Play *next;
} Play;

static Play *g_plays;
static int   g_playCount;

static void plays_reap(void) {
    Play **pp = &g_plays;
    while (*pp) {
        Play *p = *pp;
        if (p->hdr.dwFlags & WHDR_DONE) {
            pUnprepare(p->h, &p->hdr, sizeof p->hdr);
            pClose(p->h);
            free(p->data);
            *pp = p->next;
            free(p);
            g_playCount--;
        } else pp = &p->next;
    }
}

static void play_sound(const Wav *w, int volPercent, int fadeInMs, int fadeOutMs) {
    plays_reap();
    if (g_playCount >= MAX_ACTIVE_PLAYS) { dbg("too many overlapping sounds, skipped"); return; }

    Play *p = (Play *)calloc(1, sizeof *p);
    if (!p) return;
    p->data = (BYTE *)malloc(w->bytes);
    if (!p->data) { free(p); return; }

    // Volume + linear fade-in/out, applied to this ping's private copy of the samples.
    const short *src = (const short *)w->pcm;
    short *dst = (short *)p->data;
    DWORD ch = w->fmt.nChannels;
    DWORD frames = w->bytes / w->fmt.nBlockAlign;
    DWORD fin  = (DWORD)(((unsigned long long)w->fmt.nSamplesPerSec * fadeInMs)  / 1000);
    DWORD fout = (DWORD)(((unsigned long long)w->fmt.nSamplesPerSec * fadeOutMs) / 1000);
    if (fin + fout > frames && fin + fout > 0) {            // very short sound: shrink both fades
        fin  = (DWORD)((unsigned long long)fin * frames / (fin + fout));
        fout = frames - fin;
    }
    for (DWORD f = 0; f < frames; f++) {
        int gain = 1024;                                    // 1024 = full level
        if (f < fin) gain = (int)((unsigned long long)f * 1024 / fin);
        DWORD fromEnd = frames - 1 - f;
        if (fromEnd < fout) {
            int g2 = (int)((unsigned long long)fromEnd * 1024 / fout);
            if (g2 < gain) gain = g2;
        }
        for (DWORD c = 0; c < ch; c++) {
            int v = (src[f * ch + c] * volPercent) / 100;
            v = (v * gain) >> 10;
            dst[f * ch + c] = (short)(v > 32767 ? 32767 : (v < -32768 ? -32768 : v));
        }
    }

    WAVEFORMATEX fmt = w->fmt;
    if (pOpen(&p->h, WAVE_MAPPER, &fmt, 0, 0, CALLBACK_NULL) != MMSYSERR_NOERROR) {
        dbg("waveOutOpen failed"); free(p->data); free(p); return;
    }
    p->hdr.lpData = (LPSTR)p->data;
    p->hdr.dwBufferLength = w->bytes;
    if (pPrepare(p->h, &p->hdr, sizeof p->hdr) != MMSYSERR_NOERROR ||
        pWrite(p->h, &p->hdr, sizeof p->hdr) != MMSYSERR_NOERROR) {
        dbg("waveOut prepare/write failed");
        pClose(p->h); free(p->data); free(p); return;
    }
    p->next = g_plays; g_plays = p; g_playCount++;
}

// ---------------------------------------------------------------- events
static int game_is_focused(void) {
    HWND fg = GetForegroundWindow();
    if (!fg || IsIconic(fg)) return 0;
    DWORD pid = 0; GetWindowThreadProcessId(fg, &pid);
    return pid == GetCurrentProcessId();
}

static char g_warned[MAX_SOUNDS][96];
static int  g_warnedCount;

static void on_token(const char *tok, DWORD now) {
    if (!g_cfg.enabledAll) return;
    SoundDef *d = find_def(tok);
    if (!d) {
        for (int i = 0; i < g_warnedCount; i++) if (lstrcmpiA(g_warned[i], tok) == 0) return;
        if (g_warnedCount < MAX_SOUNDS) lstrcpynA(g_warned[g_warnedCount++], tok, 96);
        dbg("%s seen in log but has no entry in [SOUND]", tok);
        return;
    }
    if (!d->enabled) return;                       // switched off in [ENABLED]
    if (d->played && now - d->last < g_cfg.cooldownMs) return;

    Wav *w = cache_find(d->file);
    if (!w || !w->ok) {
        if (!d->warnedMissing) { d->warnedMissing = 1; dbg("%s: sound not available (%ls)", tok, d->file); }
        return;
    }
    int focused = game_is_focused();
    if (g_cfg.onlyUnfocused && focused) return;
    int vol = ((focused ? g_cfg.volFocused : g_cfg.volUnfocused) * d->vol) / 100;
    if (vol <= 0) return;

    play_sound(w, vol,
               d->fadeInMs  >= 0 ? d->fadeInMs  : g_cfg.fadeInMs,
               d->fadeOutMs >= 0 ? d->fadeOutMs : g_cfg.fadeOutMs);
    d->played = 1; d->last = now;
    dbg("%s -> %ls (focused=%d, volume=%d%%, active=%d)", tok, d->file, focused, vol, g_playCount);
}

// Scan text for CIV_TURN_<NAME> tokens and fire each one.
static void handle_tokens(const char *buf, DWORD len) {
    const char *p = buf, *end = buf + len;
    DWORD now = GetTickCount();
    while (p < end && (p = strstr(p, TOKEN_PREFIX)) != NULL && p < end) {
        char tok[96]; int n = 0;
        const char *q = p;
        while (q < end && n < 95 && (isalnum((unsigned char)*q) || *q == '_')) tok[n++] = *q++;
        tok[n] = 0;
        if (n > (int)strlen(TOKEN_PREFIX)) on_token(tok, now);
        p = (q > p) ? q : p + 1;
    }
}

static void log_config(const char *why) {
    dbg("%s: master=%s log=%ls volFocused=%d%% volUnfocused=%d%% fadeIn=%dms fadeOut=%dms onlyUnfocused=%d cooldown=%lums sounds=%d",
        why, g_cfg.enabledAll ? "on" : "OFF", g_cfg.luaLog, g_cfg.volFocused, g_cfg.volUnfocused,
        g_cfg.fadeInMs, g_cfg.fadeOutMs, g_cfg.onlyUnfocused, g_cfg.cooldownMs, g_defCount);
    for (int i = 0; i < g_defCount; i++)
        dbg("  [%s] %s = %ls (x%d%%, fadeIn=%dms, fadeOut=%dms)", g_defs[i].enabled ? "on " : "OFF", g_defs[i].key,
            g_defs[i].file, g_defs[i].vol,
            g_defs[i].fadeInMs  >= 0 ? g_defs[i].fadeInMs  : g_cfg.fadeInMs,
            g_defs[i].fadeOutMs >= 0 ? g_defs[i].fadeOutMs : g_cfg.fadeOutMs);
}

// ---------------------------------------------------------------- worker
static DWORD WINAPI worker(LPVOID unused) {
    (void)unused;
    CoInitializeEx(NULL, COINIT_MULTITHREADED);

    HMODULE winmm = LoadLibraryW(L"winmm.dll");
    if (winmm) {
        pOpen      = (waveOutOpen_t) GetProcAddress(winmm, "waveOutOpen");
        pPrepare   = (waveOutHdr_t)  GetProcAddress(winmm, "waveOutPrepareHeader");
        pUnprepare = (waveOutHdr_t)  GetProcAddress(winmm, "waveOutUnprepareHeader");
        pWrite     = (waveOutHdr_t)  GetProcAddress(winmm, "waveOutWrite");
        pClose     = (waveOutClose_t)GetProcAddress(winmm, "waveOutClose");
        pReset     = (waveOutReset_t)GetProcAddress(winmm, "waveOutReset");
    }
    if (!pOpen || !pPrepare || !pUnprepare || !pWrite || !pClose || !pReset) { dbg("cannot load winmm functions"); return 1; }

    read_config(&g_cfg);
    rebuild_defs();
    log_config("TurnPing v6 started");
    cache_sync();

    FILETIME iniTime; get_mtime(g_ini, &iniTime);
    LARGE_INTEGER pos; pos.QuadPart = 0;
    LONGLONG lastSize = -1;
    int first = 1, tick = 0, stable = 0;

    for (;;) {
        Sleep(250);
        plays_reap();

        if ((++tick & 1) == 0) {                       // ~every 500 ms
            FILETIME t; get_mtime(g_ini, &t);
            if (!ft_eq(t, iniTime)) {
                iniTime = t;
                wchar_t oldLog[MAX_PATH]; lstrcpyW(oldLog, g_cfg.luaLog);
                read_config(&g_cfg);
                rebuild_defs();
                log_config("ini reloaded");
                cache_sync();
                if (lstrcmpiW(oldLog, g_cfg.luaLog) != 0) { first = 1; pos.QuadPart = 0; lastSize = -1; }
            }
            cache_check_files();
        }

        HANDLE h = CreateFileW(g_cfg.luaLog, GENERIC_READ,
                               FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE,
                               NULL, OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, NULL);
        if (h == INVALID_HANDLE_VALUE) { first = 0; pos.QuadPart = 0; continue; }

        LARGE_INTEGER size;
        if (!GetFileSizeEx(h, &size)) { CloseHandle(h); continue; }

        if (first) { pos = size; first = 0; lastSize = size.QuadPart; }   // ignore old lines
        else if (size.QuadPart < pos.QuadPart) pos.QuadPart = 0;          // log truncated/recreated

        if (size.QuadPart > pos.QuadPart) {
            LONGLONG want = size.QuadPart - pos.QuadPart;
            if (want > 65536) { pos.QuadPart = size.QuadPart - 65536; want = 65536; }
            SetFilePointerEx(h, pos, NULL, FILE_BEGIN);
            static char buf[65537];
            DWORD got = 0;
            if (ReadFile(h, buf, (DWORD)want, &got, NULL) && got) {
                buf[got] = 0;
                // Only act on complete lines so a token is never split across two reads.
                DWORD use = got, nl = got;
                while (nl > 0 && buf[nl - 1] != '\n') nl--;
                if (nl == got) { stable = 0; }
                else if (nl > 0) { use = nl; stable = 0; }
                else {                                   // no newline yet: wait briefly, then accept
                    stable = (size.QuadPart == lastSize) ? stable + 1 : 0;
                    use = (stable >= 3) ? got : 0;
                }
                if (use) {
                    char keep = buf[use]; buf[use] = 0;
                    handle_tokens(buf, use);
                    buf[use] = keep;
                    pos.QuadPart += use;
                    stable = 0;
                }
            }
        }
        lastSize = size.QuadPart;
        CloseHandle(h);
    }
    return 0;
}

// The loader calls this once per plugin (cdecl, one wide-string arg, apparently the
// plugin folder). We locate our own folder from the module path instead and never block.
__declspec(dllexport) void __cdecl PluginInit(const wchar_t *folder) {
    DWORD n = 0;
    HMODULE self = NULL;
    if (GetModuleHandleExW(GET_MODULE_HANDLE_EX_FLAG_FROM_ADDRESS |
                           GET_MODULE_HANDLE_EX_FLAG_UNCHANGED_REFCOUNT,
                           (LPCWSTR)&PluginInit, &self)) {
        n = GetModuleFileNameW(self, g_folder, MAX_PATH);
    }
    if (n == 0 && folder) { lstrcpynW(g_folder, folder, MAX_PATH); n = lstrlenW(g_folder); }
    while (n > 0 && g_folder[n - 1] != L'\\' && g_folder[n - 1] != L'/') n--;
    g_folder[n] = 0;                                  // keep trailing slash
    lstrcpyW(g_dbg, g_folder); lstrcatW(g_dbg, L"turnping.log");
    lstrcpyW(g_ini, g_folder); lstrcatW(g_ini, L"turnping.ini");
    HANDLE t = CreateThread(NULL, 0, worker, NULL, 0, NULL);
    if (t) CloseHandle(t);
}

BOOL WINAPI DllMain(HINSTANCE h, DWORD reason, LPVOID r) {
    (void)r;
    if (reason == DLL_PROCESS_ATTACH) DisableThreadLibraryCalls(h);
    return TRUE;
}
