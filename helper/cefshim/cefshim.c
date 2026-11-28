/* NosMac CEF proxy: appends --in-process-gpu to the browser process
 * command line via cef_app_t.on_before_command_line_processing.
 * Layouts match CEF 109.1.18 (branch 5414) include/capi headers, Win32. */
#include <windows.h>
#include <stdio.h>
#include <string.h>

#define CEF_CALLBACK __stdcall   /* cef_export.h: OS_WIN */
#define CEF_EXPORT_FN __declspec(dllexport)

typedef unsigned short char16;
typedef struct { char16 *str; size_t length; void (*dtor)(char16 *); } cef_string_t;

typedef struct _cef_base_ref_counted_t {
  size_t size;
  void (CEF_CALLBACK *add_ref)(struct _cef_base_ref_counted_t *self);
  int (CEF_CALLBACK *release)(struct _cef_base_ref_counted_t *self);
  int (CEF_CALLBACK *has_one_ref)(struct _cef_base_ref_counted_t *self);
  int (CEF_CALLBACK *has_at_least_one_ref)(struct _cef_base_ref_counted_t *self);
} cef_base_ref_counted_t;

/* cef_command_line_t: base + 14 pointers, then append_switch (index 14 after base, offset 76). */
typedef struct _cef_command_line_t {
  cef_base_ref_counted_t base;
  void *is_valid, *is_read_only, *copy, *init_from_argv, *init_from_string,
       *reset, *get_argv, *get_command_line_string, *get_program, *set_program,
       *has_switches, *has_switch, *get_switch_value, *get_switches;
  void (CEF_CALLBACK *append_switch)(struct _cef_command_line_t *self,
                                     const cef_string_t *name);
  void *append_switch_with_value, *has_arguments, *get_arguments,
       *append_argument, *prepend_wrapper;
} cef_command_line_t;

typedef struct _cef_app_t {
  cef_base_ref_counted_t base;
  void (CEF_CALLBACK *on_before_command_line_processing)(
      struct _cef_app_t *self, const cef_string_t *process_type,
      cef_command_line_t *command_line);
  void *on_register_custom_schemes;
  void *get_resource_bundle_handler;
  void *get_browser_process_handler;
  void *get_render_process_handler;
} cef_app_t;

typedef int (__cdecl *cef_initialize_fn)(const void *args, const void *settings,
                                         cef_app_t *application, void *sandbox);

static HMODULE g_self;
static char g_dir[MAX_PATH];
static void (CEF_CALLBACK *g_orig_cb)(cef_app_t *, const cef_string_t *,
                                      cef_command_line_t *);

static void logmsg(const char *msg) {
  char path[MAX_PATH + 16];
  FILE *f;
  _snprintf(path, sizeof path, "%scefshim.log", g_dir);
  path[sizeof path - 1] = 0;
  f = fopen(path, "a");
  if (f) { fprintf(f, "%s\n", msg); fclose(f); }
}

static void CEF_CALLBACK nop_addref(cef_base_ref_counted_t *s) { (void)s; }
static int CEF_CALLBACK nop_release(cef_base_ref_counted_t *s) { (void)s; return 0; }
static int CEF_CALLBACK ret_one(cef_base_ref_counted_t *s) { (void)s; return 1; }

static void CEF_CALLBACK wrapped_cb(cef_app_t *self, const cef_string_t *pt,
                                    cef_command_line_t *cl) {
  static const char16 sw[] = {'i','n','-','p','r','o','c','e','s','s','-','g','p','u',0};
  cef_string_t name;
  if (g_orig_cb) g_orig_cb(self, pt, cl);
  if ((!pt || !pt->str || pt->length == 0) && cl && cl->append_switch) {
    name.str = (char16 *)sw;
    name.length = 14;
    name.dtor = NULL;
    cl->append_switch(cl, &name);
  }
}

static cef_app_t g_dummy_app = {
  { sizeof(cef_app_t), nop_addref, nop_release, ret_one, ret_one },
  wrapped_cb, NULL, NULL, NULL, NULL
};

CEF_EXPORT_FN int __cdecl cef_initialize(const void *args, const void *settings,
                                         cef_app_t *application, void *sandbox) {
  char path[MAX_PATH + 16];
  HMODULE real;
  cef_initialize_fn fn;
  _snprintf(path, sizeof path, "%slibcef_orig.dll", g_dir);
  path[sizeof path - 1] = 0;
  real = LoadLibraryA(path);
  if (!real) { logmsg("libcef_orig.dll load FAILED"); return 0; }
  fn = (cef_initialize_fn)(void *)GetProcAddress(real, "cef_initialize");
  if (!fn) { logmsg("cef_initialize not found in libcef_orig.dll"); return 0; }
  if (!application) {
    application = &g_dummy_app;
  } else if (application->base.size < sizeof(cef_app_t)) {
    /* base.size is the full struct size the game was built with; smaller means another ABI. */
    logmsg("application struct smaller than CEF 109's, left unpatched");
  } else if (application->on_before_command_line_processing != wrapped_cb) {
    g_orig_cb = application->on_before_command_line_processing;
    application->on_before_command_line_processing = wrapped_cb;
  }
  return fn(args, settings, application, sandbox);
}

CEF_EXPORT_FN const char *__cdecl nosmac_cefshim_version(void) {
  return "1 cef=109.1.18";
}

BOOL WINAPI DllMain(HINSTANCE h, DWORD reason, LPVOID r) {
  (void)r;
  if (reason == DLL_PROCESS_ATTACH) {
    char *p;
    g_self = (HMODULE)h;
    DisableThreadLibraryCalls(g_self);
    if (GetModuleFileNameA(g_self, g_dir, MAX_PATH - 1)) {
      p = strrchr(g_dir, '\\');
      if (p) p[1] = 0; else g_dir[0] = 0;
    }
  }
  return TRUE;
}
