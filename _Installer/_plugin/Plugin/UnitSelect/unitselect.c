// UnitSelect v1 - plays a sound when you select a unit in Civ V.
//
// How it works (same loader contract as TurnPing, but fully independent):
//   * A tiny Lua mod (UnitSelectSound.lua) prints  CIV_SELECT_<UNITTYPE>  to Lua.log
//     whenever the active player selects a unit, e.g. CIV_SELECT_WARRIOR.
//   * This plugin tails Lua.log and plays the sound mapped in unitselect.ini.
//     A specific unit entry wins; otherwise CIV_SELECT_DEFAULT is used.
//   * .wav or .mp3 (mp3 / non-16-bit wav decode via Windows Media Foundation).
//   * Optional per-sound delay:  CIV_SELECT_KILL_WARRIOR = kill.mp3, delay=1.5   (seconds)
//     [unitselect] kill_delay=1.5 is the default for kill sounds without their own delay
//   * unitselect.ini and the sound files are reloaded live.
//
// Loaded by the msimg32 proxy loader, which calls PluginInit(folder).
//
// Build (32-bit!):
//   i686-w64-mingw32-gcc -shared -O2 -s -Wall -o UnitSelect.dll unitselect.c -static-libgcc -lshell32 -lole32 -lmfuuid -luuid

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

#define MAX_ACTIVE_PLAYS 32
#define MAX_SOUNDS       1024
#define MAX_PENDING      64
#define MAX_DELAY_MS     60000
#define MAX_SEEN         1024
#define MAX_PCM_BYTES    (32u * 1024 * 1024)
#define TOKEN_PREFIX     "CIV_SELECT_"
#define KILL_PREFIX     "CIV_SELECT_KILL_"
#define DEFAULT_KEY      "CIV_SELECT_DEFAULT"

// ---------------------------------------------------------------- globals / logging
static wchar_t g_folder[MAX_PATH];
static wchar_t g_ini[MAX_PATH];
static wchar_t g_dbg[MAX_PATH];

static void dbg(const char *fmt, ...) {
    FILE *f = _wfopen(g_dbg, L"a");
    if (!f) return;
    SYSTEMTIME t; GetLocalTime(&t);
    fprintf(f, "[%02d:%02d:%02d.%03d] ", t.wHour, t.wMinute, t.wSecond, t.wMilliseconds);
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
    int     enabledAll;
    int     debug;           // log every played sound
    int     volume;          // percent 0..200
    int     fadeInMs;        // 0..2000
    int     fadeOutMs;       // 0..2000
    DWORD   cooldownMs;      // minimum gap before the SAME unit sound can retrigger
    int     pollMs;          // how often Lua.log is checked (5..250)
    int     maxOverlap;      // max simultaneous sounds (1..MAX_ACTIVE_PLAYS)
    int     interrupt;       // 1 = a new selection sound cuts off the previous one
    int     killDelayMs;     // default delay for CIV_SELECT_KILL_* sounds
} Config;

static Config g_cfg;

typedef struct {
    char    key[96];         // e.g. CIV_SELECT_WARRIOR
    wchar_t file[MAX_PATH];  // resolved path (empty = silent)
    int     silent;          // entry set to "none"
    int     vol;             // per-sound multiplier percent
    int     delayMs;         // own delay; -1 = not set
    DWORD   last;
    int     played;
    int     warnedMissing;
} SoundDef;

static SoundDef g_defs[MAX_SOUNDS];
static int      g_defCount;

// "1.5" (seconds) -> 1500 ms; returns -1 if it is not a plain number
static int parse_seconds(const wchar_t *s) {
    if (!*s || wcsspn(s, L"0123456789.") != wcslen(s)) return -1;
    wchar_t *end;
    double sec = wcstod(s, &end);
    if (*end || end == s) return -1;
    if (sec > MAX_DELAY_MS / 1000.0) sec = MAX_DELAY_MS / 1000.0;
    return (int)(sec * 1000.0 + 0.5);
}

static void read_config(Config *c) {
    wchar_t tmp[MAX_PATH];
    c->enabledAll = GetPrivateProfileIntW(L"unitselect", L"enabled", 1, g_ini);
    c->debug      = GetPrivateProfileIntW(L"unitselect", L"debug", 0, g_ini);
    c->volume     = clampi(GetPrivateProfileIntW(L"unitselect", L"volume", 50, g_ini), 0, 200);
    c->fadeInMs   = clampi(GetPrivateProfileIntW(L"unitselect", L"fade_in_ms", 3, g_ini), 0, 2000);
    c->fadeOutMs  = clampi(GetPrivateProfileIntW(L"unitselect", L"fade_out_ms", 40, g_ini), 0, 2000);
    c->cooldownMs = (DWORD)clampi(GetPrivateProfileIntW(L"unitselect", L"cooldown_ms", 80, g_ini), 0, 60000);
    c->pollMs     = clampi(GetPrivateProfileIntW(L"unitselect", L"poll_ms", 20, g_ini), 5, 250);
    c->maxOverlap = clampi(GetPrivateProfileIntW(L"unitselect", L"max_overlap", 6, g_ini), 1, MAX_ACTIVE_PLAYS);
    c->interrupt  = GetPrivateProfileIntW(L"unitselect", L"interrupt", 0, g_ini);

    GetPrivateProfileStringW(L"unitselect", L"kill_delay", L"0", tmp, MAX_PATH, g_ini);
    int kd = parse_seconds(wtrim(tmp));
    c->killDelayMs = kd < 0 ? 0 : kd;

    GetPrivateProfileStringW(L"unitselect", L"lua_log", L"", tmp, MAX_PATH, g_ini);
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

// [SOUND]:  CIV_SELECT_WARRIOR = warrior.wav, 80     (optional per-sound volume %)
//           CIV_SELECT_SETTLER = none                (silent for that unit)
static void rebuild_defs(void) {
    static wchar_t sec[65536];
    static SoundDef old[MAX_SOUNDS];
    int oldCount = g_defCount;
    memcpy(old, g_defs, sizeof(SoundDef) * oldCount);
    g_defCount = 0;

    GetPrivateProfileSectionW(L"SOUND", sec, 65536, g_ini);
    for (wchar_t *p = sec; *p; p += wcslen(p) + 1) {
        if (*p == L';' || *p == L'#') continue;
        wchar_t *eq = wcschr(p, L'=');
        if (!eq) continue;
        *eq = 0;
        wchar_t *k = wtrim(p), *v = wtrim(eq + 1);
        if (!*k || !*v || g_defCount >= MAX_SOUNDS) continue;

        // optional ", volume" and ", delay=ms" after the file name, in either order
        int vol = 100, delay = -1;
        wchar_t *comma;
        while ((comma = wcsrchr(v, L',')) != NULL) {
            wchar_t *r = wtrim(comma + 1);
            int isDelay = _wcsnicmp(r, L"delay", 5) == 0;
            if (isDelay) {
                r = wtrim(r + 5);
                if (*r != L'=') break;
                r = wtrim(r + 1);
            }
            if (isDelay) {
                int ms = parse_seconds(r);
                if (ms < 0) break;
                delay = ms;
            } else {
                if (!*r || wcsspn(r, L"0123456789") != wcslen(r)) break;
                vol = clampi(_wtoi(r), 0, 400);
            }
            *comma = 0; v = wtrim(v);
        }
        SoundDef *d = &g_defs[g_defCount++];
        memset(d, 0, sizeof *d);
        WideCharToMultiByte(CP_ACP, 0, k, -1, d->key, sizeof d->key, NULL, NULL);
        d->vol = vol;
        d->delayMs = delay;
        if (_wcsicmp(v, L"none") == 0 || _wcsicmp(v, L"off") == 0) d->silent = 1;
        else resolve_path(d->file, v);
    }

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
    BYTE  *pcm;
    DWORD  bytes;
    int    ok;
    FILETIME mtime;
    wchar_t path[MAX_PATH];
    int    used;
} Wav;

static Wav g_cache[MAX_SOUNDS];

static void wav_free(Wav *w) { free(w->pcm); memset(w, 0, sizeof *w); }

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
        if (w->pcm && dataLen) { memcpy(w->pcm, data, dataLen); w->bytes = dataLen; w->fmt = fmt; w->ok = 1; }
        else ok = 0;
    }
    free(buf);
    return ok;
}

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
        dbg("loaded %ls (decoded, %lu Hz, %u ch, %.2f s)", path, w->fmt.nSamplesPerSec, w->fmt.nChannels,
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

static void cache_sync(void) {
    for (int i = 0; i < MAX_SOUNDS; i++) g_cache[i].used = 0;
    for (int i = 0; i < g_defCount; i++) if (!g_defs[i].silent && g_defs[i].file[0]) cache_acquire(g_defs[i].file);
    for (int i = 0; i < MAX_SOUNDS; i++) if (g_cache[i].path[0] && !g_cache[i].used) wav_free(&g_cache[i]);
}

static void cache_check_files(void) {
    for (int i = 0; i < MAX_SOUNDS; i++) {
        Wav *w = &g_cache[i];
        if (!w->path[0]) continue;
        FILETIME t; get_mtime(w->path, &t);
        if (!ft_eq(t, w->mtime)) {
            Sleep(100);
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

static void plays_interrupt(void) {
    for (Play *p = g_plays; p; p = p->next) pReset(p->h);   // marks headers done
    plays_reap();
}

static void play_sound(const Wav *w, int volPercent) {
    plays_reap();
    if (g_cfg.interrupt) plays_interrupt();
    if (g_playCount >= g_cfg.maxOverlap) { if (g_cfg.debug) dbg("overlap limit reached, skipped"); return; }

    Play *p = (Play *)calloc(1, sizeof *p);
    if (!p) return;
    p->data = (BYTE *)malloc(w->bytes);
    if (!p->data) { free(p); return; }

    const short *src = (const short *)w->pcm;
    short *dst = (short *)p->data;
    DWORD ch = w->fmt.nChannels;
    DWORD frames = w->bytes / w->fmt.nBlockAlign;
    DWORD fin  = (DWORD)(((unsigned long long)w->fmt.nSamplesPerSec * g_cfg.fadeInMs)  / 1000);
    DWORD fout = (DWORD)(((unsigned long long)w->fmt.nSamplesPerSec * g_cfg.fadeOutMs) / 1000);
    if (fin + fout > frames && fin + fout > 0) {
        fin  = (DWORD)((unsigned long long)fin * frames / (fin + fout));
        fout = frames - fin;
    }
    for (DWORD f = 0; f < frames; f++) {
        int gain = 1024;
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
static char g_seen[MAX_SEEN][96];
static int  g_seenCount;

static void note_seen(const char *tok, const char *using_) {
    for (int i = 0; i < g_seenCount; i++) if (lstrcmpiA(g_seen[i], tok) == 0) return;
    if (g_seenCount < MAX_SEEN) lstrcpynA(g_seen[g_seenCount++], tok, 96);
    dbg("first selection of %s -> %s (add \"%s = file.wav\" to [SOUND] for its own sound)", tok, using_, tok);
}

// sounds waiting for their delay to run out
typedef struct { char key[96]; DWORD start, wait; int active; } Pending;
static Pending g_pending[MAX_PENDING];

static void start_sound(const SoundDef *d) {
    SoundDef *m = find_def(d->key);
    Wav *w = cache_find(d->file);
    if (!w || !w->ok) {
        if (m && !m->warnedMissing) { m->warnedMissing = 1; dbg("%s: sound not available (%ls)", d->key, d->file); }
        return;
    }
    int vol = (g_cfg.volume * d->vol) / 100;
    if (vol <= 0) return;
    play_sound(w, vol);
    if (g_cfg.debug) dbg("%s -> %ls (volume=%d%%, active=%d)", d->key, d->file, vol, g_playCount);
}

static void pending_run(void) {
    DWORD now = GetTickCount();
    for (int i = 0; i < MAX_PENDING; i++) {
        Pending *q = &g_pending[i];
        if (!q->active || now - q->start < q->wait) continue;
        q->active = 0;
        SoundDef *d = find_def(q->key);   // looked up again in case the ini was reloaded
        if (d && !d->silent && g_cfg.enabledAll) start_sound(d);
    }
}

static void on_token(const char *tok, DWORD now) {
    if (!g_cfg.enabledAll) return;
    SoundDef *d = find_def(tok);
    if (!d) {
        d = find_def(DEFAULT_KEY);
        note_seen(tok, d ? "default sound" : "no sound (no CIV_SELECT_DEFAULT either)");
        if (!d) return;
    }
    if (d->silent) return;
    if (d->played && now - d->last < g_cfg.cooldownMs) return;

    d->played = 1; d->last = now;
    int delay = d->delayMs;
    if (delay < 0) delay = _strnicmp(tok, KILL_PREFIX, strlen(KILL_PREFIX)) == 0 ? g_cfg.killDelayMs : 0;
    if (!delay) { start_sound(d); return; }
    for (int i = 0; i < MAX_PENDING; i++) {
        Pending *q = &g_pending[i];
        if (q->active) continue;
        lstrcpynA(q->key, d->key, sizeof q->key);
        q->start = now; q->wait = (DWORD)delay; q->active = 1;
        return;
    }
    dbg("too many delayed sounds waiting, skipped %s", d->key);
}

static void handle_tokens(const char *buf, DWORD len) {
    const char *p = buf, *end = buf + len;
    DWORD now = GetTickCount();
    size_t plen = strlen(TOKEN_PREFIX);
    while (p < end && (p = strstr(p, TOKEN_PREFIX)) != NULL && p < end) {
        char tok[96]; int n = 0;
        const char *q = p;
        while (q < end && n < 95 && (isalnum((unsigned char)*q) || *q == '_')) tok[n++] = *q++;
        tok[n] = 0;
        if (n > (int)plen) on_token(tok, now);
        p = (q > p) ? q : p + 1;
    }
}

static void log_config(const char *why) {
    dbg("%s: master=%s log=%ls volume=%d%% fadeIn=%dms fadeOut=%dms cooldown=%lums poll=%dms overlap=%d interrupt=%d sounds=%d",
        why, g_cfg.enabledAll ? "on" : "OFF", g_cfg.luaLog, g_cfg.volume, g_cfg.fadeInMs, g_cfg.fadeOutMs,
        g_cfg.cooldownMs, g_cfg.pollMs, g_cfg.maxOverlap, g_cfg.interrupt, g_defCount);
    if (!find_def(DEFAULT_KEY)) dbg("note: no CIV_SELECT_DEFAULT entry in [SOUND]; units without their own entry stay silent");
    for (int i = 0; i < g_defCount; i++)
        dbg("  %s = %ls (x%d%%, delay=%dms, -1=default)", g_defs[i].key, g_defs[i].silent ? L"(silent)" : g_defs[i].file, g_defs[i].vol, g_defs[i].delayMs);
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
    log_config("UnitSelect v1 started");
    cache_sync();

    FILETIME iniTime; get_mtime(g_ini, &iniTime);
    LARGE_INTEGER pos; pos.QuadPart = 0;
    LONGLONG lastSize = -1;
    int first = 1, stable = 0;
    DWORD lastCheck = GetTickCount();

    for (;;) {
        Sleep((DWORD)g_cfg.pollMs);
        plays_reap();
        pending_run();

        DWORD tnow = GetTickCount();
        if (tnow - lastCheck >= 500) {               // ini + sound file hot reload
            lastCheck = tnow;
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
    g_folder[n] = 0;
    lstrcpyW(g_dbg, g_folder); lstrcatW(g_dbg, L"unitselect.log");
    lstrcpyW(g_ini, g_folder); lstrcatW(g_ini, L"unitselect.ini");
    HANDLE t = CreateThread(NULL, 0, worker, NULL, 0, NULL);
    if (t) CloseHandle(t);
}

BOOL WINAPI DllMain(HINSTANCE h, DWORD reason, LPVOID r) {
    (void)r;
    if (reason == DLL_PROCESS_ATTACH) DisableThreadLibraryCalls(h);
    return TRUE;
}
