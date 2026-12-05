// IlhanPC - GPU probe (diagnostics only). Finds out, step by step, what the phone's graphics stack lets this app do:
//   1. the phone's Vulkan: create an instance, list the GPUs
//   2. the phone's own EGL / OpenGL ES: initialise a display, create a context, read GL_RENDERER
//   3. ANGLE (bundled lib*_angle.so): the same, with the Vulkan, OpenGL ES and null back ends
// It is built twice: as a shared library (called inside the app process, where the phone's graphics environment is set up) and as a
// program (started like the virgl server is, as a separate process). Comparing both shows whether the process makes the difference.
// No Vulkan/EGL headers are needed: everything is loaded with dlopen and the few structures are written out by hand.
#include <dlfcn.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>

static FILE *out;
#define P(...)                    \
  do {                            \
    fprintf(out, __VA_ARGS__);    \
    fputc('\n', out);             \
    fflush(out);                  \
  } while (0)

// ---- Vulkan (only the parts used) ----
struct AppInfo {
  uint32_t sType;
  const void *pNext;
  const char *pApplicationName;
  uint32_t applicationVersion;
  const char *pEngineName;
  uint32_t engineVersion;
  uint32_t apiVersion;
};
struct InstanceInfo {
  uint32_t sType;
  const void *pNext;
  uint32_t flags;
  const AppInfo *pApplicationInfo;
  uint32_t enabledLayerCount;
  const char *const *ppEnabledLayerNames;
  uint32_t enabledExtensionCount;
  const char *const *ppEnabledExtensionNames;
};

static void probe_vulkan() {
  P("== Vulkan (the phone's libvulkan.so)");
  void *lib = dlopen("libvulkan.so", RTLD_NOW);
  if (!lib) {
    P("libvulkan.so cannot be loaded: %s", dlerror());
    return;
  }
  typedef void *(*GetProc)(void *, const char *);
  GetProc gipa = (GetProc)dlsym(lib, "vkGetInstanceProcAddr");
  if (!gipa) {
    P("vkGetInstanceProcAddr not found");
    return;
  }
  typedef int32_t (*CreateInstance)(const InstanceInfo *, const void *, void **);
  CreateInstance create = (CreateInstance)gipa(nullptr, "vkCreateInstance");
  if (!create) {
    P("vkCreateInstance not found");
    return;
  }
  AppInfo app = {0, nullptr, "ilhanpc-probe", 1, "none", 1, (1u << 22) | (0u << 12)};  // Vulkan 1.0
  InstanceInfo info = {1, nullptr, 0, &app, 0, nullptr, 0, nullptr};
  void *inst = nullptr;
  int32_t r = create(&info, nullptr, &inst);
  P("vkCreateInstance -> %d%s", r, r == 0 ? " (ok)" : "  (-3 = VK_ERROR_INITIALIZATION_FAILED, -9 = VK_ERROR_INCOMPATIBLE_DRIVER)");
  if (r != 0 || !inst) return;
  typedef int32_t (*Enum)(void *, uint32_t *, void **);
  typedef void (*Props)(void *, void *);
  typedef void (*Destroy)(void *, const void *);
  Enum enumerate = (Enum)gipa(inst, "vkEnumeratePhysicalDevices");
  Props props = (Props)gipa(inst, "vkGetPhysicalDeviceProperties");
  Destroy destroy = (Destroy)gipa(inst, "vkDestroyInstance");
  if (enumerate && props) {
    void *devs[8];
    uint32_t n = 8;
    int32_t e = enumerate(inst, &n, devs);
    P("vkEnumeratePhysicalDevices -> %d, %u device(s)", e, n);
    for (uint32_t i = 0; i < n && i < 8; i++) {
      alignas(8) unsigned char buf[1024];
      memset(buf, 0, sizeof buf);
      props(devs[i], buf);
      uint32_t api, drv, vendor, device;
      memcpy(&api, buf + 0, 4);
      memcpy(&drv, buf + 4, 4);
      memcpy(&vendor, buf + 8, 4);
      memcpy(&device, buf + 12, 4);
      P("  GPU %u: %.256s  (Vulkan %u.%u.%u, vendor 0x%x, device 0x%x, driver 0x%x)", i, (const char *)(buf + 20), api >> 22,
        (api >> 12) & 0x3ff, api & 0xfff, vendor, device, drv);
    }
  }
  if (destroy) destroy(inst, nullptr);
}

// ---- EGL / OpenGL ES ----
typedef void *(*GetProcAddr)(const char *);
typedef void *(*EglGetDisplay)(void *);
typedef void *(*EglGetPlatformDisplay)(uint32_t, void *, const int32_t *);
typedef uint32_t (*EglInit)(void *, int32_t *, int32_t *);
typedef const char *(*EglQuery)(void *, int32_t);
typedef int32_t (*EglGetError)(void);
typedef uint32_t (*EglChoose)(void *, const int32_t *, void **, int32_t, int32_t *);
typedef void *(*EglPbuffer)(void *, void *, const int32_t *);
typedef void *(*EglContext)(void *, void *, void *, const int32_t *);
typedef uint32_t (*EglMake)(void *, void *, void *, void *);
typedef uint32_t (*EglTerm)(void *);
typedef uint32_t (*EglBind)(uint32_t);
typedef const unsigned char *(*GlString)(uint32_t);

// Initialise a display, make an OpenGL ES 3 context current on a small pbuffer and print what the GL driver says.
static void run_display(void *lib, void *dpy, const char *what) {
  EglInit init = (EglInit)dlsym(lib, "eglInitialize");
  EglQuery query = (EglQuery)dlsym(lib, "eglQueryString");
  EglGetError err = (EglGetError)dlsym(lib, "eglGetError");
  EglChoose choose = (EglChoose)dlsym(lib, "eglChooseConfig");
  EglPbuffer pbuffer = (EglPbuffer)dlsym(lib, "eglCreatePbufferSurface");
  EglContext ctx = (EglContext)dlsym(lib, "eglCreateContext");
  EglMake make = (EglMake)dlsym(lib, "eglMakeCurrent");
  EglTerm term = (EglTerm)dlsym(lib, "eglTerminate");
  EglBind bind = (EglBind)dlsym(lib, "eglBindAPI");
  GetProcAddr gpa = (GetProcAddr)dlsym(lib, "eglGetProcAddress");
  if (!init || !query || !err || !choose || !pbuffer || !ctx || !make || !gpa) {
    P("%s: the EGL library lacks some functions", what);
    return;
  }
  int32_t maj = 0, min = 0;
  if (!init(dpy, &maj, &min)) {
    P("%s: eglInitialize FAILED, eglGetError = 0x%x (0x3001 not initialized, 0x3003 bad attribute, 0x3008 bad display)", what, err());
    return;
  }
  P("%s: EGL %d.%d  vendor=%s  version=%s", what, maj, min, query(dpy, 0x3053), query(dpy, 0x3054));
  const char *ext = query(dpy, 0x3055);
  P("%s: surfaceless platform extension: %s", what, ext && strstr(ext, "EGL_MESA_platform_surfaceless") ? "yes" : "no");
  if (bind) bind(0x30A0);  // EGL_OPENGL_ES_API
  const int32_t cfg_attr[] = {0x3033, 1, 0x3040, 0x40, 0x3038};  // pbuffer, OpenGL ES 3, end
  void *cfg = nullptr;
  int32_t n = 0;
  if (!choose(dpy, cfg_attr, &cfg, 1, &n) || n < 1) {
    const int32_t cfg2[] = {0x3033, 1, 0x3040, 4, 0x3038};  // OpenGL ES 2
    if (!choose(dpy, cfg2, &cfg, 1, &n) || n < 1) {
      P("%s: no usable EGL config (error 0x%x)", what, err());
      if (term) term(dpy);
      return;
    }
  }
  const int32_t pb_attr[] = {0x3057, 64, 0x3056, 64, 0x3038};
  void *surf = pbuffer(dpy, cfg, pb_attr);
  const int32_t ctx_attr[] = {0x3098, 3, 0x3038};
  void *c = ctx(dpy, cfg, nullptr, ctx_attr);
  if (!c) {
    const int32_t ctx2[] = {0x3098, 2, 0x3038};
    c = ctx(dpy, cfg, nullptr, ctx2);
  }
  if (!c || !surf) {
    P("%s: cannot create a context / surface (error 0x%x)", what, err());
    if (term) term(dpy);
    return;
  }
  if (!make(dpy, surf, surf, c)) {
    P("%s: eglMakeCurrent failed (error 0x%x)", what, err());
  } else {
    GlString gs = (GlString)gpa("glGetString");
    if (gs) {
      P("%s: GL_RENDERER = %s", what, (const char *)gs(0x1F01));
      P("%s: GL_VERSION  = %s", what, (const char *)gs(0x1F02));
    } else {
      P("%s: glGetString not available", what);
    }
    make(dpy, nullptr, nullptr, nullptr);
  }
  if (term) term(dpy);
}

static void probe_system_egl() {
  P("== the phone's own EGL / OpenGL ES (/system/lib64/libEGL.so)");
  void *lib = dlopen("libEGL.so", RTLD_NOW);
  if (!lib) {
    P("libEGL.so cannot be loaded: %s", dlerror());
    return;
  }
  EglGetDisplay get = (EglGetDisplay)dlsym(lib, "eglGetDisplay");
  if (!get) {
    P("eglGetDisplay not found");
    return;
  }
  run_display(lib, get(nullptr), "system EGL");
}

static void probe_angle(const char *libdir, const char *ending, const char *label) {
  char path[600];
  snprintf(path, sizeof path, "%s/libEGL_%s.so", libdir, ending);
  P("== ANGLE %s (%s)", label, path);
  void *lib = dlopen(path, RTLD_NOW);
  if (!lib) {
    P("cannot be loaded: %s", dlerror());
    return;
  }
  EglGetPlatformDisplay get = (EglGetPlatformDisplay)dlsym(lib, "eglGetPlatformDisplayEXT");
  if (!get) {
    GetProcAddr gpa = (GetProcAddr)dlsym(lib, "eglGetProcAddress");
    if (gpa) get = (EglGetPlatformDisplay)gpa("eglGetPlatformDisplayEXT");
  }
  if (!get) {
    P("eglGetPlatformDisplayEXT not found");
    return;
  }
  const struct {
    const char *name;
    int32_t type;
  } kinds[] = {{"Vulkan back end", 0x3450}, {"OpenGL ES back end", 0x320E}, {"null back end", 0x33AE}};
  for (auto &k : kinds) {
    const int32_t attr[] = {0x3203, k.type, 0x3038};  // EGL_PLATFORM_ANGLE_TYPE_ANGLE
    void *dpy = get(0x3202, nullptr, attr);          // EGL_PLATFORM_ANGLE_ANGLE
    if (!dpy) {
      P("%s: no display", k.name);
      continue;
    }
    run_display(lib, dpy, k.name);
  }
}

extern "C" int gpuprobe_run(const char *outpath, const char *libdir) {
  out = fopen(outpath, "w");
  if (!out) return 1;
  P("-- built-in probe, running as: %s", outpath);
  probe_vulkan();
  probe_system_egl();
  probe_angle(libdir, "angle", "mode angle  (vulkan-null build)");
  probe_angle(libdir, "angl2", "mode angle2 (vulkan build)");
  probe_angle(libdir, "angl3", "mode angle3 (gl build)");
  P("-- probe finished");
  fclose(out);
  return 0;
}

#ifdef PROBE_MAIN
int main(int argc, char **argv) {
  out = stdout;
  const char *libdir = argc > 1 ? argv[1] : ".";
  P("-- running as a separate process");
  probe_vulkan();
  probe_system_egl();
  probe_angle(libdir, "angle", "mode angle  (vulkan-null build)");
  probe_angle(libdir, "angl2", "mode angle2 (vulkan build)");
  probe_angle(libdir, "angl3", "mode angle3 (gl build)");
  P("-- probe finished");
  return 0;
}
#endif
