/* gfpipe: emulates the Gameforge Client JSON-RPC named pipe for NostaleClientX,
 * serving several game clients at once.
 * Usage: gfpipe.exe <auth-dir> [log-file]
 * auth-dir holds pending "<anything>.auth" files (line 1 = one-time authorization
 * code, line 2 = account name). Each new client pid is bound to the oldest pending
 * file, which is scrubbed and deleted. Exits when "gfpipe.stop" appears in auth-dir. */
#define _WIN32_WINNT 0x0600
#include <windows.h>
#include <stdlib.h>
#include <stdio.h>
#include <string.h>

#define PIPE_NAME "\\\\.\\pipe\\GameforgeClientJSONRPC"
#define BUFSZ 65536

#define MAXENT 64

typedef struct {
    DWORD pid;
    int used, codeUsed;
    char code[512], name[1024];
} Ent;

static Ent g_tab[MAXENT];
static char g_dir[MAX_PATH], g_stop[MAX_PATH + 16];
static const char *g_log;
static CRITICAL_SECTION g_cs;

static void logline(const char *dir, const char *s, size_t n)
{
    FILE *f;
    if (!g_log) return;
    EnterCriticalSection(&g_cs);
    if ((f = fopen(g_log, "ab")) != NULL) {
        fputs(dir, f);
        fwrite(s, 1, n, f);
        fputc('\n', f);
        fclose(f);
    }
    LeaveCriticalSection(&g_cs);
}

/* ---- minimal JSON scanning ---- */
static const char *skip_ws(const char *p, const char *e)
{
    while (p < e && (*p == ' ' || *p == '\t' || *p == '\r' || *p == '\n')) p++;
    return p;
}

/* returns pointer just past the value starting at p (string, object, array or primitive) */
static const char *skip_val(const char *p, const char *e)
{
    int depth = 0, str = 0;
    p = skip_ws(p, e);
    if (p < e && *p != '"' && *p != '{' && *p != '[') {
        while (p < e && !strchr(",}] \t\r\n", *p)) p++;
        return p;
    }
    for (; p < e; p++) {
        if (str) {
            if (*p == '\\') p++;
            else if (*p == '"') { str = 0; if (!depth) return p + 1; }
        } else if (*p == '"') str = 1;
        else if (*p == '{' || *p == '[') depth++;
        else if ((*p == '}' || *p == ']') && --depth == 0) return p + 1;
    }
    return e;
}

/* find top-level key in the object [s,e); value token span goes to *vs,*ve */
static int find_key(const char *s, const char *e, const char *key, const char **vs, const char **ve)
{
    const char *p = skip_ws(s, e), *k, *ke;
    size_t kl = strlen(key);
    if (p >= e || *p != '{') return 0;
    p++;
    for (;;) {
        while (p < e && (*p == ',' || strchr(" \t\r\n", *p))) p++;
        if (p >= e || *p != '"') return 0;
        k = p + 1;
        p = skip_val(p, e);
        ke = p - 1;
        p = skip_ws(p, e);
        if (p >= e || *p != ':') return 0;
        p = skip_ws(p + 1, e);
        *vs = p;
        *ve = skip_val(p, e);
        if ((size_t)(ke - k) == kl && !memcmp(k, key, kl)) return *ve > *vs;
        p = *ve;
    }
}

/* length of the first complete JSON object in [b,b+n) (offset of its end), 0 if incomplete */
static size_t obj_end(const char *b, size_t n)
{
    const char *p = memchr(b, '{', n);
    if (!p) return 0;
    {
        const char *q = skip_val(p, b + n);
        return (q > p && q[-1] == '}') ? (size_t)(q - b) : 0;
    }
}

static size_t esc(char *o, const char *s)
{
    char *w = o;
    for (; *s; s++) {
        unsigned char c = (unsigned char)*s;
        if (c == '"' || c == '\\') { *w++ = '\\'; *w++ = (char)c; }
        else if (c < 0x20) w += sprintf(w, "\\u%04x", c);
        else *w++ = (char)c;
    }
    *w = 0;
    return (size_t)(w - o);
}

/* ---- pid table and auth-file binding ---- */
static DWORD client_pid(HANDLE h)
{
    typedef BOOL (WINAPI *fn_t)(HANDLE, PULONG);
    static fn_t fn;
    ULONG pid = 0;
    if (!fn) fn = (fn_t)GetProcAddress(GetModuleHandleA("kernel32.dll"), "GetNamedPipeClientProcessId");
    if (!fn || !fn(h, &pid)) return 0;
    return (DWORD)pid;
}

/* drop entries whose process has exited; caller holds g_cs */
static void cleanup(void)
{
    int i;
    for (i = 0; i < MAXENT; i++) {
        HANDLE p;
        int dead = 0;
        if (!g_tab[i].used) continue;
        p = OpenProcess(SYNCHRONIZE, FALSE, g_tab[i].pid);
        if (!p) dead = GetLastError() != ERROR_ACCESS_DENIED;
        else { dead = WaitForSingleObject(p, 0) == WAIT_OBJECT_0; CloseHandle(p); }
        if (dead) { SecureZeroMemory(&g_tab[i], sizeof g_tab[i]); }
    }
}

/* read, scrub and delete an auth file into e */
static int load_auth(const char *path, Ent *e)
{
    char data[2048], zero[2048] = {0};
    DWORD n = 0, w;
    char *p = data, *nl;
    HANDLE f = CreateFileA(path, GENERIC_READ | GENERIC_WRITE, 0, NULL, OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, NULL);
    if (f == INVALID_HANDLE_VALUE) return 0;
    ReadFile(f, data, sizeof data - 1, &n, NULL);
    SetFilePointer(f, 0, NULL, FILE_BEGIN);
    WriteFile(f, zero, n, &w, NULL);
    FlushFileBuffers(f);
    CloseHandle(f);
    DeleteFileA(path);
    data[n] = 0;
    if (!memcmp(p, "\xEF\xBB\xBF", 3)) p += 3;
    if ((nl = strchr(p, '\n')) != NULL) *nl++ = 0;
    p[strcspn(p, "\r")] = 0;
    snprintf(e->code, sizeof e->code, "%.500s", p);
    if (nl) {
        nl[strcspn(nl, "\r\n")] = 0;
        snprintf(e->name, sizeof e->name, "%.1000s", nl);
    }
    SecureZeroMemory(data, sizeof data);
    return 1;
}

/* find the oldest pending *.auth in g_dir (last-write time, then name); 0 if none */
static int oldest_auth(char *name, size_t sz)
{
    WIN32_FIND_DATAA fd;
    char pat[MAX_PATH + 8];
    HANDLE h;
    int found = 0;
    snprintf(pat, sizeof pat, "%s\\*.auth", g_dir);
    h = FindFirstFileA(pat, &fd);
    if (h == INVALID_HANDLE_VALUE) return 0;
    {
        FILETIME best = {0, 0};
        do {
            size_t l = strlen(fd.cFileName);
            int c;
            if ((fd.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY) || l < 5 || _stricmp(fd.cFileName + l - 5, ".auth")) continue;
            c = found ? CompareFileTime(&fd.ftLastWriteTime, &best) : -1;
            if (c < 0 || (c == 0 && strcmp(fd.cFileName, name) < 0)) {
                snprintf(name, sz, "%s", fd.cFileName);
                best = fd.ftLastWriteTime;
                found = 1;
            }
        } while (FindNextFileA(h, &fd));
    }
    FindClose(h);
    return found;
}

/* table entry for pid, binding it to the oldest pending file if needed (NULL = unbound).
 * Caller holds g_cs. */
static Ent *bind_pid(DWORD pid)
{
    char name[MAX_PATH], path[2 * MAX_PATH + 2];
    Ent *e = NULL;
    int i;
    if (!pid) return NULL;
    for (i = 0; i < MAXENT; i++)
        if (g_tab[i].used && g_tab[i].pid == pid) return &g_tab[i];
    if (!oldest_auth(name, sizeof name)) return NULL;
    for (i = 0; i < 2 && !e; i++) {
        int j;
        for (j = 0; j < MAXENT; j++)
            if (!g_tab[j].used) { e = &g_tab[j]; break; }
        if (!e) cleanup();
    }
    if (!e) return NULL;
    snprintf(path, sizeof path, "%s\\%s", g_dir, name);
    memset(e, 0, sizeof *e);
    if (!load_auth(path, e)) return NULL;
    e->pid = pid;
    e->used = 1;
    {
        char msg[MAX_PATH + 64];
        int l = snprintf(msg, sizeof msg, "bind pid=%lu entry=%s", (unsigned long)pid, name);
        logline("** ", msg, (size_t)l);
    }
    return e;
}

/* ---- request handling ---- */
static void handle(HANDLE h, DWORD pid, const char *req, size_t n)
{
    static const char hdr[] = ",\"jsonrpc\":\"2.0\",\"result\":\"";
    char *out = malloc(BUFSZ + 4096), *res = malloc(BUFSZ + 16);
    const char *e = req + n, *vs, *ve, *ps, *pe;
    char method[128] = "";
    size_t l, idl = 0;
    int isauth = 0;
    DWORD wr;

    if (!out || !res) goto done;
    strcpy(res, "true");
    if (find_key(req, e, "method", &vs, &ve) && *vs == '"' && ve - vs >= 2 && (size_t)(ve - vs - 2) < sizeof method) {
        memcpy(method, vs + 1, (size_t)(ve - vs - 2));
        method[ve - vs - 2] = 0;
    }
    if (!strcmp(method, "ClientLibrary.initSession")) {
        if (find_key(req, e, "params", &ps, &pe) && find_key(ps, pe, "sessionId", &vs, &ve) &&
            *vs == '"' && ve - vs >= 2) {
            memcpy(res, vs + 1, (size_t)(ve - vs - 2)); /* already JSON-escaped */
            res[ve - vs - 2] = 0;
        }
    } else if (!strcmp(method, "ClientLibrary.queryAuthorizationCode")) {
        Ent *en;
        res[0] = 0;
        EnterCriticalSection(&g_cs);
        en = bind_pid(pid);
        if (en && !en->codeUsed) {
            en->codeUsed = 1; /* single use per pid */
            esc(res, en->code);
            isauth = res[0] != 0;
        }
        LeaveCriticalSection(&g_cs);
    } else if (!strcmp(method, "ClientLibrary.queryGameAccountName")) {
        Ent *en;
        res[0] = 0;
        EnterCriticalSection(&g_cs);
        en = bind_pid(pid);
        if (en) esc(res, en->name);
        LeaveCriticalSection(&g_cs);
    }

    strcpy(out, "{\"id\":");
    l = 6;
    if (find_key(req, e, "id", &vs, &ve) && (size_t)(ve - vs) < BUFSZ) {
        idl = (size_t)(ve - vs);
        memcpy(out + l, vs, idl);
        l += idl;
    } else { memcpy(out + l, "null", 4); l += 4; }
    memcpy(out + l, hdr, sizeof hdr - 1);
    l += sizeof hdr - 1;
    {   /* log version first (never the code), then the real reply */
        size_t rl = strlen(res);
        char *lg = malloc(l + rl + 32);
        if (lg) {
            memcpy(lg, out, l);
            strcpy(lg + l, isauth ? "<code>\"}" : "");
            if (!isauth) { memcpy(lg + l, res, rl); strcpy(lg + l + rl, "\"}"); }
            logline("-> ", lg, strlen(lg));
            free(lg);
        }
        memcpy(out + l, res, rl);
        l += rl;
        memcpy(out + l, "\"}", 2);
        l += 2;
    }
    WriteFile(h, out, (DWORD)l, &wr, NULL);
    FlushFileBuffers(h);
done:
    free(out);
    free(res);
}

static DWORD WINAPI client(LPVOID arg)
{
    HANDLE h = (HANDLE)arg;
    DWORD pid = client_pid(h);
    char *buf = malloc(BUFSZ + 1);
    size_t len = 0, end;
    DWORD got;

    while (buf && ReadFile(h, buf + len, (DWORD)(BUFSZ - len), &got, NULL) && got) {
        len += got;
        while (len && (end = obj_end(buf, len)) != 0) {
            logline("<- ", buf, end);
            handle(h, pid, buf, end);
            memmove(buf, buf + end, len - end);
            len -= end;
        }
        if (len >= BUFSZ) len = 0; /* oversized garbage: drop */
    }
    free(buf);
    DisconnectNamedPipe(h);
    CloseHandle(h);
    return 0;
}

static DWORD WINAPI acceptor(LPVOID arg)
{
    int ready = 0;
    (void)arg;
    for (;;) {
        HANDLE h = CreateNamedPipeA(PIPE_NAME, PIPE_ACCESS_DUPLEX,
                                    PIPE_TYPE_BYTE | PIPE_READMODE_BYTE | PIPE_WAIT,
                                    PIPE_UNLIMITED_INSTANCES, BUFSZ, BUFSZ, 0, NULL);
        HANDLE t;
        if (h == INVALID_HANDLE_VALUE) { Sleep(200); continue; }
        if (!ready) { ready = 1; fputs("READY\n", stdout); fflush(stdout); }
        if (ConnectNamedPipe(h, NULL) || GetLastError() == ERROR_PIPE_CONNECTED) {
            t = CreateThread(NULL, 0, client, h, 0, NULL);
            if (t) CloseHandle(t); else CloseHandle(h);
        } else CloseHandle(h);
    }
    return 0;
}

int main(int argc, char **argv)
{
    DWORD lastclean = GetTickCount();
    size_t l;
    if (argc < 2) { fprintf(stderr, "usage: gfpipe <auth-dir> [log-file]\n"); return 2; }
    g_log = argc > 2 ? argv[2] : NULL;
    InitializeCriticalSection(&g_cs);
    snprintf(g_dir, sizeof g_dir, "%s", argv[1]);
    for (l = strlen(g_dir); l > 1 && (g_dir[l - 1] == '\\' || g_dir[l - 1] == '/'); ) g_dir[--l] = 0;
    snprintf(g_stop, sizeof g_stop, "%s\\gfpipe.stop", g_dir);
    if (!CreateThread(NULL, 0, acceptor, NULL, 0, NULL)) return 1;
    for (;;) {
        if (GetFileAttributesA(g_stop) != INVALID_FILE_ATTRIBUTES) {
            DeleteFileA(g_stop);
            ExitProcess(0);
        }
        if (GetTickCount() - lastclean >= 5000) {
            lastclean = GetTickCount();
            EnterCriticalSection(&g_cs);
            cleanup();
            LeaveCriticalSection(&g_cs);
        }
        Sleep(500);
    }
}
