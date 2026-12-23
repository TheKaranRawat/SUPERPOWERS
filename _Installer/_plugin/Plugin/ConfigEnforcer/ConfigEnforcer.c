/* ConfigEnforcer: Civ 5 loader plugin. Forces values into the user's config.ini at startup.
 * PluginInit runs inside the loader's DllMain, so only kernel32/advapi32 calls are used.
 * Build: i686-w64-mingw32-gcc -O2 -shared -static-libgcc ConfigEnforcer.c -o ConfigEnforcer.dll -ladvapi32 */
#include <windows.h>
#include <string.h>
#include <stdio.h>

#define PATHN 1024
#define MAXCFG (1 << 20)
static HANDLE g_log = INVALID_HANDLE_VALUE;

static void logline(const char *a, const char *b, const char *c)
{
    char s[1024]; DWORD n;
    if (g_log == INVALID_HANDLE_VALUE) return;
    s[0] = 0;
    lstrcpynA(s, a, 200);
    if (b) { char t[400]; lstrcpynA(t, b, 400); lstrcatA(s, t); }
    if (c) { char t[400]; lstrcpynA(t, c, 400); lstrcatA(s, t); }
    lstrcatA(s, "\r\n");
    WriteFile(g_log, s, lstrlenA(s), &n, NULL);
}

static char *trim(char *s, char *e)          /* returns start, terminates at end */
{
    while (s < e && (*s == ' ' || *s == '\t')) s++;
    while (e > s && (e[-1] == ' ' || e[-1] == '\t' || e[-1] == '\r' || e[-1] == '\n')) e--;
    *e = 0;
    return s;
}

/* Replace buf[at, at+oldn) with s. buf has MAXCFG capacity. */
static int splice(char *buf, size_t *len, size_t at, size_t oldn, const char *s)
{
    size_t n = strlen(s);
    if (*len - oldn + n >= MAXCFG) return 0;
    memmove(buf + at + n, buf + at + oldn, *len - at - oldn);
    memcpy(buf + at, s, n);
    *len = *len - oldn + n;
    return 1;
}

/* Sets [sec] key = val, keeping comments and layout. Returns 1 if the text changed. */
static int set_value(char *buf, size_t *len, const char *sec, const char *key, const char *val)
{
    size_t pos = 0, insert_at = 0;
    int in = 0, found_sec = 0, found_key = 0, changed = 0;
    char line[2048], add[2048] = {0};

    if (*len >= 3 && !memcmp(buf, "\xEF\xBB\xBF", 3)) pos = 3;
    while (pos < *len) {
        char *nl = memchr(buf + pos, '\n', *len - pos);
        size_t next = nl ? (size_t)(nl - buf) + 1 : *len;
        size_t n = next - pos;
        if (n < sizeof line) {
            char *t, *eq;
            memcpy(line, buf + pos, n);
            t = trim(line, line + n);
            if (*t == '[') {
                char *close = strchr(t, ']');
                in = 0;
                if (close) { *close = 0; in = !lstrcmpiA(t + 1, sec); }
                if (in) { found_sec = 1; insert_at = next; }
            } else if (in && *t && *t != ';') {
                insert_at = next;
                eq = strchr(t, '=');
                if (eq) {
                    char *k = trim(t, eq);
                    if (!lstrcmpiA(k, key)) {
                        char *old = trim(eq + 1, eq + 1 + strlen(eq + 1));
                        found_key = 1;
                        if (strcmp(old, val)) {
                            char *req = memchr(buf + pos, '=', n);
                            size_t a = (size_t)(req - buf) + 1, b = next;
                            while (b > a && (buf[b-1] == '\r' || buf[b-1] == '\n')) b--;
                            _snprintf(add, sizeof add - 1, " %s", val);
                            if (splice(buf, len, a, b - a, add)) {
                                logline("changed: ", key, NULL);
                                logline("  old=", old, NULL);
                                logline("  new=", val, NULL);
                                next = next - (b - a) + strlen(add);
                                changed = 1;
                            }
                        }
                    }
                }
            }
        }
        pos = next;
    }
    if (found_key) return changed;

    add[0] = 0;
    if (!found_sec) {
        insert_at = *len;
        _snprintf(add, sizeof add - 1, "\r\n[%s]\r\n", sec);
    } else if (insert_at && buf[insert_at - 1] != '\n') {
        lstrcpyA(add, "\r\n");
    }
    _snprintf(add + lstrlenA(add), sizeof add - 1 - lstrlenA(add), "%s = %s\r\n", key, val);
    if (!splice(buf, len, insert_at, 0, add)) return 0;
    logline("added: ", key, NULL);
    return 1;
}

/* Documents path from the registry (follows OneDrive / moved folders). */
static int documents_dir(wchar_t *out)
{
    HKEY h; wchar_t raw[PATHN] = {0}; DWORD cb = sizeof raw - sizeof(wchar_t), type = 0, n;
    if (!RegOpenKeyExW(HKEY_CURRENT_USER, L"Software\\Microsoft\\Windows\\CurrentVersion\\Explorer\\User Shell Folders",
                       0, KEY_QUERY_VALUE, &h)) {
        LONG r = RegQueryValueExW(h, L"Personal", NULL, &type, (BYTE *)raw, &cb);
        RegCloseKey(h);
        if (!r && (type == REG_SZ || type == REG_EXPAND_SZ)) {
            n = ExpandEnvironmentStringsW(raw, out, PATHN);
            if (n && n <= PATHN) return 1;
        }
    }
    n = ExpandEnvironmentStringsW(L"%USERPROFILE%\\Documents", out, PATHN);
    return n && n <= PATHN;
}

static void enforce(const wchar_t *ini, const wchar_t *target)
{
    static wchar_t names[8192], body[32768];
    HANDLE f; DWORD size, got = 0, attr;
    char *buf; size_t len; int changes = 0;
    wchar_t tmp[PATHN + 8];

    f = CreateFileW(target, GENERIC_READ, FILE_SHARE_READ, NULL, OPEN_EXISTING, 0, NULL);
    if (f == INVALID_HANDLE_VALUE) { logline("config.ini not found; run the game once so it gets created", NULL, NULL); return; }
    size = GetFileSize(f, NULL);
    buf = (size < MAXCFG / 2) ? HeapAlloc(GetProcessHeap(), 0, MAXCFG) : NULL;
    if (!buf || !ReadFile(f, buf, size, &got, NULL) || got != size) {
        logline("could not read config.ini", NULL, NULL);
        CloseHandle(f);
        if (buf) HeapFree(GetProcessHeap(), 0, buf);
        return;
    }
    CloseHandle(f);
    len = size;
    if (len >= 2 && (!memcmp(buf, "\xFF\xFE", 2) || !memcmp(buf, "\xFE\xFF", 2))) {
        logline("config.ini is UTF-16; left untouched", NULL, NULL);
        goto done;
    }

    GetPrivateProfileSectionNamesW(names, 8192, ini);
    for (wchar_t *s = names; *s; s += lstrlenW(s) + 1) {
        char sec[256] = {0};
        if (!lstrcmpiW(s, L"ConfigEnforcer")) continue;
        WideCharToMultiByte(CP_ACP, 0, s, -1, sec, sizeof sec - 1, NULL, NULL);
        GetPrivateProfileSectionW(s, body, 32768, ini);
        for (wchar_t *p = body; *p; p += lstrlenW(p) + 1) {
            char kv[1024] = {0}, *eq, *k, *v;
            if (!WideCharToMultiByte(CP_ACP, 0, p, -1, kv, sizeof kv - 1, NULL, NULL)) continue;
            eq = strchr(kv, '=');
            if (!eq || kv[0] == ';') continue;
            v = trim(eq + 1, eq + 1 + strlen(eq + 1));
            k = trim(kv, eq);
            if (*k) changes += set_value(buf, &len, sec, k, v);
        }
    }
    if (!changes) { logline("nothing to change", NULL, NULL); goto done; }

    /* write a temp file, then swap it in, so a failure can't truncate config.ini */
    lstrcpyW(tmp, target); lstrcatW(tmp, L".tmp");
    f = CreateFileW(tmp, GENERIC_WRITE, 0, NULL, CREATE_ALWAYS, FILE_ATTRIBUTE_NORMAL, NULL);
    if (f == INVALID_HANDLE_VALUE) { logline("cannot create temp file", NULL, NULL); goto done; }
    if (!WriteFile(f, buf, (DWORD)len, &got, NULL) || got != len) {
        CloseHandle(f); DeleteFileW(tmp); logline("write failed", NULL, NULL); goto done;
    }
    CloseHandle(f);
    attr = GetFileAttributesW(target);
    if (attr & FILE_ATTRIBUTE_READONLY) SetFileAttributesW(target, attr & ~FILE_ATTRIBUTE_READONLY);
    if (!MoveFileExW(tmp, target, MOVEFILE_REPLACE_EXISTING)) { DeleteFileW(tmp); logline("could not replace config.ini", NULL, NULL); }
    else logline("config.ini saved", NULL, NULL);
    if (attr & FILE_ATTRIBUTE_READONLY) SetFileAttributesW(target, attr);
done:
    HeapFree(GetProcessHeap(), 0, buf);
}

__declspec(dllexport) void __cdecl PluginInit(const wchar_t *folder)
{
    static wchar_t ini[PATHN], logp[PATHN], target[PATHN * 2], docs[PATHN], custom[PATHN];
    if (!folder || lstrlenW(folder) > PATHN - 64) return;
    lstrcpyW(ini, folder);  lstrcatW(ini, L"ConfigEnforcer.ini");
    lstrcpyW(logp, folder); lstrcatW(logp, L"ConfigEnforcer.log");
    g_log = CreateFileW(logp, GENERIC_WRITE, FILE_SHARE_READ, NULL, CREATE_ALWAYS, 0, NULL);

    if (GetFileAttributesW(ini) == INVALID_FILE_ATTRIBUTES) {
        logline("ConfigEnforcer.ini not found next to the DLL", NULL, NULL);
    } else if (!GetPrivateProfileIntW(L"ConfigEnforcer", L"Enabled", 1, ini)) {
        logline("disabled in ini", NULL, NULL);
    } else {
        GetPrivateProfileStringW(L"ConfigEnforcer", L"ConfigPath", L"", custom, PATHN, ini);
        if (custom[0]) {
            DWORD n = ExpandEnvironmentStringsW(custom, target, PATHN);
            if (n && n <= PATHN) enforce(ini, target);
        } else if (documents_dir(docs)) {
            lstrcpyW(target, docs);
            lstrcatW(target, L"\\My Games\\Sid Meier's Civilization 5\\config.ini");
            enforce(ini, target);
        }
    }
    if (g_log != INVALID_HANDLE_VALUE) { CloseHandle(g_log); g_log = INVALID_HANDLE_VALUE; }
}
