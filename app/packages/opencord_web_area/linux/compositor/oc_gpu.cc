// GPU buffers: the render node, the dmabuf formats offered on it, and the
// read-back worker. Started from the trial's spike_gpu.cc, with these
// differences:
// - the read-back is asynchronous: jobs go to the worker, results come back
//   through an eventfd that the compositor watches on its main context;
// - the client's buffer is sampled as an external texture and drawn into
//   our own RGBA texture, then read: drivers that can't attach an imported
//   dmabuf to a framebuffer (NVIDIA) or can only sample it still work, and
//   so does a buffer made on another GPU (where the driver can import it);
// - shutdown waits for the job in progress (2 s at most) and frees EGL and
//   GBM; the worker never touches anything but GpuShared and its Dmabufs.
#include "oc_gpu.h"

#include <drm_fourcc.h>
#include <epoxy/egl.h>
#include <epoxy/gl.h>
#include <fcntl.h>
#include <gbm.h>
#include <glib.h>
#include <sys/eventfd.h>
#include <sys/stat.h>
#include <unistd.h>
#include <xf86drm.h>

#include <algorithm>
#include <cerrno>
#include <chrono>
#include <condition_variable>
#include <cstring>
#include <deque>
#include <mutex>
#include <thread>

#include "oc_compositor.h"  // Dmabuf

#ifndef EGL_DRM_RENDER_NODE_FILE_EXT
#define EGL_DRM_RENDER_NODE_FILE_EXT 0x3377
#endif

namespace oc {

namespace {

constexpr auto kStopWait = std::chrono::seconds(2);
// Making a read-back context again after a failed try: at most 4 tries a
// second, then fewer down to one every 8 s.
constexpr auto kRetryFirst = std::chrono::milliseconds(250);
constexpr auto kRetryMost = std::chrono::milliseconds(8000);

const uint32_t kFormats[] = {DRM_FORMAT_ARGB8888, DRM_FORMAT_XRGB8888,
                             DRM_FORMAT_ABGR8888, DRM_FORMAT_XBGR8888};

// EGL extension entry points, looked up by hand: epoxy resolves extensions
// against a current display, and these are called where there is none.
template <typename T>
T Proc(const char* name) {
  return reinterpret_cast<T>(eglGetProcAddress(name));
}

std::string RenderNodeOfDevice(dev_t dev) {
  drmDevicePtr device = nullptr;
  if (drmGetDeviceFromDevId(dev, 0, &device) != 0)
    return "";
  std::string node;
  if (device->available_nodes & (1 << DRM_NODE_RENDER))
    node = device->nodes[DRM_NODE_RENDER];
  drmFreeDevice(&device);
  return node;
}

bool HasExtension(const char* list, const char* name) {
  if (!list)
    return false;
  const size_t n = strlen(name);
  for (const char* p = list; (p = strstr(p, name)); p += n)
    if ((p == list || p[-1] == ' ') && (p[n] == ' ' || p[n] == '\0'))
      return true;
  return false;
}

}  // namespace

std::string render_node_of_egl_display(void* egl_display) {
  auto display = static_cast<EGLDisplay>(egl_display);
  if (display == EGL_NO_DISPLAY)
    return "";
  const char* client = eglQueryString(EGL_NO_DISPLAY, EGL_EXTENSIONS);
  if (!HasExtension(client, "EGL_EXT_device_query") &&
      !HasExtension(client, "EGL_EXT_device_base"))
    return "";
  auto query_display =
      Proc<PFNEGLQUERYDISPLAYATTRIBEXTPROC>("eglQueryDisplayAttribEXT");
  auto query_device =
      Proc<PFNEGLQUERYDEVICESTRINGEXTPROC>("eglQueryDeviceStringEXT");
  EGLAttrib device = 0;
  if (!query_display || !query_device ||
      !query_display(display, EGL_DEVICE_EXT, &device) || !device)
    return "";
  auto egl_device = reinterpret_cast<EGLDeviceEXT>(device);
  const char* extensions = query_device(egl_device, EGL_EXTENSIONS);
  if (HasExtension(extensions, "EGL_EXT_device_drm_render_node")) {
    const char* node =
        query_device(egl_device, EGL_DRM_RENDER_NODE_FILE_EXT);
    if (node && *node)
      return node;
  }
  // The primary node (/dev/dri/cardN), and the render node of that device.
  if (HasExtension(extensions, "EGL_EXT_device_drm")) {
    const char* card = query_device(egl_device, EGL_DRM_DEVICE_FILE_EXT);
    struct stat st;
    if (card && stat(card, &st) == 0 && S_ISCHR(st.st_mode))
      return RenderNodeOfDevice(st.st_rdev);
  }
  return "";
}

std::vector<std::string> render_nodes() {
  std::vector<std::string> out;
  drmDevicePtr devices[16];
  int n = drmGetDevices2(0, devices, 16);
  for (int i = 0; i < n; i++)
    if (devices[i]->available_nodes & (1 << DRM_NODE_RENDER))
      out.push_back(devices[i]->nodes[DRM_NODE_RENDER]);
  if (n > 0)
    drmFreeDevices(devices, n);
  return out;
}

// ---------------------------------------------------------------------------
// The worker's state

struct Job {
  uint64_t id = 0;
  int client = 0;
  std::shared_ptr<const Dmabuf> buffer;
};

struct GpuShared {
  int drm_fd = -1;
  gbm_device* gbm = nullptr;
  EGLDisplay display = EGL_NO_DISPLAY;
  EGLContext context = EGL_NO_CONTEXT;
  int wake_fd = -1;  // eventfd: results wait

  std::mutex lock;
  std::condition_variable wake;  // a job, quit, or the worker's state
  std::deque<Job> jobs;
  std::vector<ReadBackResult> results;
  bool quit = false;
  bool started = false;  // the worker set its context up (or failed to)
  bool start_ok = false;
  std::string start_error, renderer;
  bool exited = false;

  // The worker's GL objects (only it touches them, and the context once it
  // runs: after a GPU reset it makes a new one).
  GLuint program = 0, target = 0, framebuffer = 0;
  GLint sampler = -1;
  int target_w = 0, target_h = 0;
  GLint max_size = 0;
  bool robust = false;       // the context is lost on a GPU reset, and says so
  bool reset_status = false;  // glGetGraphicsResetStatus can be asked
  bool reset_khr = false;     // as glGetGraphicsResetStatusKHR
  // Reset, and no new context could be made: tried again at `retry_at`,
  // the wait doubling from kRetryFirst to kRetryMost.
  bool lost = false;
  std::chrono::steady_clock::time_point retry_at;
  std::chrono::milliseconds retry_wait{0};

  // Test builds' switches (OC_COMPOSITOR_TESTING; tests/compositor), read
  // when the GPU opens: OC_TEST_READBACK_DELAY_MS (each read-back waits so
  // long first), OC_TEST_READBACK_FAIL (below), OC_TEST_GPU_MAX_SIZE (caps
  // max_size) and OC_TEST_RECREATE_FAIL (below).
  int test_delay_ms = 0;
  // OC_TEST_READBACK_FAIL: comma-separated, a word for each read-back from
  // the first ("ok", "worker", or a reset: "guilty", "innocent",
  // "unknown"); every later one is left alone.
  std::deque<std::string> test_plan;
  int test_max_size = 0;
  int test_recreate_failures = 0;  // the first N new contexts fail

  ~GpuShared() {
    if (display != EGL_NO_DISPLAY) {
      if (context != EGL_NO_CONTEXT)
        eglDestroyContext(display, context);
      eglTerminate(display);
    }
    if (gbm)
      gbm_device_destroy(gbm);
    if (drm_fd >= 0)
      close(drm_fd);
    if (wake_fd >= 0)
      close(wake_fd);
  }
};

namespace {

const char kVertex[] =
    "attribute vec2 p;\n"
    "varying vec2 t;\n"
    "void main() { t = p * 0.5 + 0.5; gl_Position = vec4(p, 0.0, 1.0); }\n";
// highp where the fragment stage has it: mediump may be 16 bits, too few to
// tell a 4096-wide buffer's columns apart.
const char kFragment[] =
    "#extension GL_OES_EGL_image_external : require\n"
    "#ifdef GL_FRAGMENT_PRECISION_HIGH\n"
    "precision highp float;\n"
    "#else\n"
    "precision mediump float;\n"
    "#endif\n"
    "varying vec2 t;\n"
    "uniform samplerExternalOES s;\n"
    "void main() { gl_FragColor = texture2D(s, t); }\n";

GLuint Compile(GLenum kind, const char* text, std::string* error) {
  GLuint shader = glCreateShader(kind);
  glShaderSource(shader, 1, &text, nullptr);
  glCompileShader(shader);
  GLint ok = 0;
  glGetShaderiv(shader, GL_COMPILE_STATUS, &ok);
  if (!ok) {
    char log[256] = "";
    glGetShaderInfoLog(shader, sizeof(log), nullptr, log);
    *error = std::string("shader: ") + log;
    glDeleteShader(shader);
    return 0;
  }
  return shader;
}

bool SetUpGl(GpuShared* g, std::string* error) {
  if (!eglMakeCurrent(g->display, EGL_NO_SURFACE, EGL_NO_SURFACE,
                      g->context)) {
    *error = "eglMakeCurrent failed";
    return false;
  }
  const char* renderer = (const char*)glGetString(GL_RENDERER);
  g->renderer = renderer ? renderer : "?";
  if (!epoxy_has_gl_extension("GL_OES_EGL_image_external")) {
    *error = "no GL_OES_EGL_image_external";
    return false;
  }
  GLuint vs = Compile(GL_VERTEX_SHADER, kVertex, error);
  GLuint fs = vs ? Compile(GL_FRAGMENT_SHADER, kFragment, error) : 0;
  if (!fs) {
    if (vs)
      glDeleteShader(vs);
    return false;
  }
  g->program = glCreateProgram();
  glAttachShader(g->program, vs);
  glAttachShader(g->program, fs);
  glBindAttribLocation(g->program, 0, "p");
  glLinkProgram(g->program);
  glDeleteShader(vs);
  glDeleteShader(fs);
  GLint linked = 0;
  glGetProgramiv(g->program, GL_LINK_STATUS, &linked);
  if (!linked) {
    *error = "the read-back program didn't link";
    return false;
  }
  g->sampler = glGetUniformLocation(g->program, "s");
  GLint dims[2] = {0, 0};
  glGetIntegerv(GL_MAX_TEXTURE_SIZE, &g->max_size);
  glGetIntegerv(GL_MAX_VIEWPORT_DIMS, dims);
  g->max_size = std::min({g->max_size, dims[0], dims[1]});
  if (g->test_max_size > 0)
    g->max_size = std::min<GLint>(g->max_size, g->test_max_size);
  g->reset_khr = epoxy_has_gl_extension("GL_KHR_robustness");
  g->reset_status = g->robust && (g->reset_khr ||
                                  epoxy_has_gl_extension("GL_EXT_robustness"));
  glGenTextures(1, &g->target);
  glGenFramebuffers(1, &g->framebuffer);
  return true;
}

// Deletes the worker's GL objects (if a context is current: `current`)
// and forgets them.
void DeleteGlObjects(GpuShared* g, bool current = true) {
  if (current && g->program)
    glDeleteProgram(g->program);
  if (current && g->target)
    glDeleteTextures(1, &g->target);
  if (current && g->framebuffer)
    glDeleteFramebuffers(1, &g->framebuffer);
  g->program = g->target = g->framebuffer = 0;
  g->sampler = -1;
  g->target_w = g->target_h = 0;
}

void TearDownGl(GpuShared* g) {
  DeleteGlObjects(g, !g->lost);
  eglMakeCurrent(g->display, EGL_NO_SURFACE, EGL_NO_SURFACE, EGL_NO_CONTEXT);
  eglReleaseThread();
}

// A GLES 2 context without a config or surface; lost on a GPU reset (and
// telling so) where EGL_EXT_create_context_robustness allows.
EGLContext CreateContext(GpuShared* g) {
  const char* extensions = eglQueryString(g->display, EGL_EXTENSIONS);
  if (HasExtension(extensions, "EGL_EXT_create_context_robustness")) {
    const EGLint robust[] = {EGL_CONTEXT_CLIENT_VERSION, 2,
                             EGL_CONTEXT_OPENGL_RESET_NOTIFICATION_STRATEGY_EXT,
                             EGL_LOSE_CONTEXT_ON_RESET_EXT, EGL_NONE};
    EGLContext context = eglCreateContext(g->display, EGL_NO_CONFIG_KHR,
                                          EGL_NO_CONTEXT, robust);
    if (context != EGL_NO_CONTEXT) {
      g->robust = true;
      return context;
    }
  }
  g->robust = false;
  const EGLint plain[] = {EGL_CONTEXT_CLIENT_VERSION, 2, EGL_NONE};
  return eglCreateContext(g->display, EGL_NO_CONFIG_KHR, EGL_NO_CONTEXT,
                          plain);
}

// GL_NO_ERROR, or how the GPU was reset since the context was made (it is
// lost then): GL_GUILTY_CONTEXT_RESET if by what it drew, else
// GL_INNOCENT_CONTEXT_RESET or GL_UNKNOWN_CONTEXT_RESET. `fake` is a test
// switch's word, or "".
GLenum ResetStatus(GpuShared* g, const std::string& fake) {
  GLenum fake_status = fake == "guilty"     ? GL_GUILTY_CONTEXT_RESET_KHR
                       : fake == "innocent" ? GL_INNOCENT_CONTEXT_RESET_KHR
                       : fake == "unknown"  ? GL_UNKNOWN_CONTEXT_RESET_KHR
                                            : GL_NO_ERROR;
  if (fake_status != GL_NO_ERROR) {
    DeleteGlObjects(g);  // as if lost with the context
    return fake_status;
  }
  if (!g->reset_status)
    return GL_NO_ERROR;
  return g->reset_khr ? glGetGraphicsResetStatusKHR()
                      : glGetGraphicsResetStatusEXT();
}

// After a reset: a new context and GL objects. If none can be made, read-
// backs fail (their frames dropped, their clients kept) until a later try
// works; tries are spaced out (kRetryFirst, doubling to kRetryMost).
void Recover(GpuShared* g) {
  DeleteGlObjects(g, !g->lost);  // the lost context's names: harmless
  eglMakeCurrent(g->display, EGL_NO_SURFACE, EGL_NO_SURFACE, EGL_NO_CONTEXT);
  if (g->context != EGL_NO_CONTEXT)
    eglDestroyContext(g->display, g->context);
  eglBindAPI(EGL_OPENGL_ES_API);  // per thread
  g->context = CreateContext(g);
  if (g->context != EGL_NO_CONTEXT && g->test_recreate_failures > 0) {
    g->test_recreate_failures--;
    eglDestroyContext(g->display, g->context);
    g->context = EGL_NO_CONTEXT;
  }
  std::string error;
  if (g->context == EGL_NO_CONTEXT || !SetUpGl(g, &error)) {
    if (g->context != EGL_NO_CONTEXT) {
      DeleteGlObjects(g);
      eglMakeCurrent(g->display, EGL_NO_SURFACE, EGL_NO_SURFACE,
                     EGL_NO_CONTEXT);
      eglDestroyContext(g->display, g->context);
      g->context = EGL_NO_CONTEXT;
    }
    g->lost = true;
    g->retry_wait = g->retry_wait.count() == 0
                        ? std::chrono::milliseconds(kRetryFirst)
                        : std::min<std::chrono::milliseconds>(
                              g->retry_wait * 2, kRetryMost);
    g->retry_at = std::chrono::steady_clock::now() + g->retry_wait;
    g_warning("[compositor] no read-back context after a GPU reset (%s); "
              "tried again in %lld ms",
              error.empty() ? "eglCreateContext failed" : error.c_str(),
              (long long)g->retry_wait.count());
    return;
  }
  g->lost = false;
  g->retry_wait = std::chrono::milliseconds(0);
  g_message("[compositor] the GPU was reset: a new read-back context");
}

EGLImage Import(GpuShared* g, const Dmabuf& b, std::string* error) {
  static const EGLAttrib kFd[] = {
      EGL_DMA_BUF_PLANE0_FD_EXT, EGL_DMA_BUF_PLANE1_FD_EXT,
      EGL_DMA_BUF_PLANE2_FD_EXT, EGL_DMA_BUF_PLANE3_FD_EXT};
  static const EGLAttrib kOffset[] = {
      EGL_DMA_BUF_PLANE0_OFFSET_EXT, EGL_DMA_BUF_PLANE1_OFFSET_EXT,
      EGL_DMA_BUF_PLANE2_OFFSET_EXT, EGL_DMA_BUF_PLANE3_OFFSET_EXT};
  static const EGLAttrib kPitch[] = {
      EGL_DMA_BUF_PLANE0_PITCH_EXT, EGL_DMA_BUF_PLANE1_PITCH_EXT,
      EGL_DMA_BUF_PLANE2_PITCH_EXT, EGL_DMA_BUF_PLANE3_PITCH_EXT};
  static const EGLAttrib kLo[] = {
      EGL_DMA_BUF_PLANE0_MODIFIER_LO_EXT, EGL_DMA_BUF_PLANE1_MODIFIER_LO_EXT,
      EGL_DMA_BUF_PLANE2_MODIFIER_LO_EXT, EGL_DMA_BUF_PLANE3_MODIFIER_LO_EXT};
  static const EGLAttrib kHi[] = {
      EGL_DMA_BUF_PLANE0_MODIFIER_HI_EXT, EGL_DMA_BUF_PLANE1_MODIFIER_HI_EXT,
      EGL_DMA_BUF_PLANE2_MODIFIER_HI_EXT, EGL_DMA_BUF_PLANE3_MODIFIER_HI_EXT};
  std::vector<EGLAttrib> a = {EGL_WIDTH, b.width, EGL_HEIGHT, b.height,
                              EGL_LINUX_DRM_FOURCC_EXT, (EGLAttrib)b.format};
  for (int i = 0; i < b.n_planes && i < 4; i++) {
    a.insert(a.end(), {kFd[i], b.fds[i], kOffset[i], (EGLAttrib)b.offsets[i],
                       kPitch[i], (EGLAttrib)b.strides[i], kLo[i],
                       (EGLAttrib)(b.modifier & 0xffffffff), kHi[i],
                       (EGLAttrib)(b.modifier >> 32)});
  }
  a.push_back(EGL_NONE);
  EGLImage image = eglCreateImage(g->display, EGL_NO_CONTEXT,
                                  EGL_LINUX_DMA_BUF_EXT, nullptr, a.data());
  if (image == EGL_NO_IMAGE) {
    char text[64];
    snprintf(text, sizeof(text), "eglCreateImage error 0x%x", eglGetError());
    *error = text;
  }
  return image;
}

// Draws the client's buffer into our RGBA texture and reads it.
bool ReadBackNow(GpuShared* g, const Dmabuf& b, ReadBackResult* r) {
  r->width = b.width;
  r->height = b.height;
  if (b.width <= 0 || b.height <= 0 || b.width > g->max_size ||
      b.height > g->max_size) {
    r->error = "larger than the GPU's textures";
    return false;
  }
  if (g->lost) {
    r->error = "no read-back context since a GPU reset";
    return false;
  }
  EGLImage image = Import(g, b, &r->error);
  if (image == EGL_NO_IMAGE) {
    r->buffer_fault = true;
    return false;
  }
  while (glGetError() != GL_NO_ERROR) {
  }
  GLuint source = 0;
  glGenTextures(1, &source);
  glBindTexture(GL_TEXTURE_EXTERNAL_OES, source);
  glTexParameteri(GL_TEXTURE_EXTERNAL_OES, GL_TEXTURE_MIN_FILTER, GL_NEAREST);
  glTexParameteri(GL_TEXTURE_EXTERNAL_OES, GL_TEXTURE_MAG_FILTER, GL_NEAREST);
  glEGLImageTargetTexture2DOES(GL_TEXTURE_EXTERNAL_OES, image);
  bool ok = glGetError() == GL_NO_ERROR;
  if (!ok) {
    r->error = "the driver can't sample the buffer";
    r->buffer_fault = true;
  }
  if (ok && (g->target_w != b.width || g->target_h != b.height)) {
    glBindTexture(GL_TEXTURE_2D, g->target);
    glTexImage2D(GL_TEXTURE_2D, 0, GL_RGBA, b.width, b.height, 0, GL_RGBA,
                 GL_UNSIGNED_BYTE, nullptr);
    glBindFramebuffer(GL_FRAMEBUFFER, g->framebuffer);
    glFramebufferTexture2D(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0,
                           GL_TEXTURE_2D, g->target, 0);
    g->target_w = b.width;
    g->target_h = b.height;
  }
  if (ok) {
    glBindFramebuffer(GL_FRAMEBUFFER, g->framebuffer);
    ok = glCheckFramebufferStatus(GL_FRAMEBUFFER) == GL_FRAMEBUFFER_COMPLETE;
    if (!ok) {
      r->error = "no framebuffer of that size";
      g->target_w = g->target_h = 0;
    }
  }
  if (ok) {
    // The quad's bottom (t = 0) is the buffer's first row, drawn into GL's
    // row 0, which glReadPixels returns first: top row first.
    static const float kQuad[] = {-1, -1, 1, -1, -1, 1, 1, 1};
    glViewport(0, 0, b.width, b.height);
    glUseProgram(g->program);
    glActiveTexture(GL_TEXTURE0);
    glBindTexture(GL_TEXTURE_EXTERNAL_OES, source);
    glUniform1i(g->sampler, 0);
    glVertexAttribPointer(0, 2, GL_FLOAT, GL_FALSE, 0, kQuad);
    glEnableVertexAttribArray(0);
    glDrawArrays(GL_TRIANGLE_STRIP, 0, 4);
    r->pixels.resize((size_t)b.width * b.height * 4);
    glPixelStorei(GL_PACK_ALIGNMENT, 4);
    glReadPixels(0, 0, b.width, b.height, GL_RGBA, GL_UNSIGNED_BYTE,
                 r->pixels.data());
    ok = glGetError() == GL_NO_ERROR;
    if (!ok)
      r->error = "glReadPixels failed";
  }
  if (ok && (b.format == DRM_FORMAT_XRGB8888 ||
             b.format == DRM_FORMAT_XBGR8888)) {
    for (size_t i = 3; i < r->pixels.size(); i += 4)
      r->pixels[i] = 255;  // the X byte is undefined
  }
  glBindTexture(GL_TEXTURE_EXTERNAL_OES, 0);
  glDeleteTextures(1, &source);
  eglDestroyImage(g->display, image);
  if (!ok)
    r->pixels.clear();
  return ok;
}

void Worker(std::shared_ptr<GpuShared> g) {
  std::string error;
  const bool ok = SetUpGl(g.get(), &error);
  {
    std::lock_guard<std::mutex> hold(g->lock);
    g->started = true;
    g->start_ok = ok;
    g->start_error = error;
  }
  g->wake.notify_all();
  while (ok) {
    Job job;
    {
      std::unique_lock<std::mutex> hold(g->lock);
      g->wake.wait(hold, [&] { return g->quit || !g->jobs.empty(); });
      if (g->quit)
        break;
      job = std::move(g->jobs.front());
      g->jobs.pop_front();
    }
    ReadBackResult r;
    r.job = job.id;
    r.client = job.client;
    std::string fake;  // a test switch's word for this read-back
    if (!g->test_plan.empty()) {
      fake = g->test_plan.front();
      g->test_plan.pop_front();
    }
    if (g->test_delay_ms > 0)
      std::this_thread::sleep_for(std::chrono::milliseconds(g->test_delay_ms));
    if (g->lost && std::chrono::steady_clock::now() >= g->retry_at)
      Recover(g.get());
    if (fake == "worker") {
      r.width = job.buffer->width;
      r.height = job.buffer->height;
      r.error = "a worker failure (test switch)";
    } else {
      r.ok = ReadBackNow(g.get(), *job.buffer, &r);
    }
    const GLenum reset = g->lost ? GL_NO_ERROR : ResetStatus(g.get(), fake);
    if (reset != GL_NO_ERROR) {
      // Whatever this read-back gave is lost. The driver may blame what it
      // drew, this buffer: then its client goes. Otherwise the client's
      // resets in a row are counted (ReadBacksDone), a failed import too.
      const bool guilty = reset == GL_GUILTY_CONTEXT_RESET_KHR;
      r.ok = false;
      r.buffer_fault = guilty;
      r.reset = !guilty;
      r.error = guilty ? "the GPU was reset by this buffer's read-back"
                       : "the GPU was reset";
      r.pixels.clear();
      Recover(g.get());
    }
    job.buffer.reset();  // its files may close here
    {
      std::lock_guard<std::mutex> hold(g->lock);
      g->results.push_back(std::move(r));
    }
    const uint64_t one = 1;
    if (write(g->wake_fd, &one, sizeof(one)) < 0 && errno != EAGAIN)
      g_warning("[compositor] read-back wake-up failed: %s", strerror(errno));
  }
  TearDownGl(g.get());
  {
    std::lock_guard<std::mutex> hold(g->lock);
    g->jobs.clear();
    g->exited = true;
  }
  g->wake.notify_all();
}

// The formats offered: our four with every modifier the driver samples
// (those it samples only as external textures if `external`).
std::vector<GpuFormat> QueryFormats(GpuShared* g, bool external) {
  std::vector<GpuFormat> out;
  auto query = Proc<PFNEGLQUERYDMABUFMODIFIERSEXTPROC>(
      "eglQueryDmaBufModifiersEXT");
  if (!query)
    return out;
  for (uint32_t format : kFormats) {
    EGLint n = 0;
    if (!query(g->display, format, 0, nullptr, nullptr, &n) || n <= 0)
      continue;
    std::vector<EGLuint64KHR> modifiers(n);
    std::vector<EGLBoolean> only_external(n);
    if (!query(g->display, format, n, modifiers.data(), only_external.data(),
               &n))
      continue;
    for (int i = 0; i < n; i++) {
      if (only_external[i] && !external)
        continue;  // the embedder may import it into a 2D texture
      const int planes =
          gbm_device_get_format_modifier_plane_count(g->gbm, format,
                                                     modifiers[i]);
      if (planes < 1 || planes > 4)
        continue;
      out.push_back({format, modifiers[i], planes});
    }
  }
  return out;
}

}  // namespace

// ---------------------------------------------------------------------------
// Gpu

std::unique_ptr<Gpu> Gpu::Open(const std::string& node,
                               bool external,
                               std::string* error) {
  auto g = std::make_shared<GpuShared>();
  struct stat st;
  g->drm_fd = open(node.c_str(), O_RDWR | O_CLOEXEC);
  if (g->drm_fd < 0 || fstat(g->drm_fd, &st) != 0 || !S_ISCHR(st.st_mode)) {
    *error = "can't open " + node + ": " + strerror(errno);
    return nullptr;
  }
  if (drmGetNodeTypeFromFd(g->drm_fd) != DRM_NODE_RENDER) {
    *error = node + " isn't a render node";
    return nullptr;
  }
  g->gbm = gbm_create_device(g->drm_fd);
  if (!g->gbm) {
    *error = "no GBM on " + node;
    return nullptr;
  }
  auto get_display =
      Proc<PFNEGLGETPLATFORMDISPLAYEXTPROC>("eglGetPlatformDisplayEXT");
  g->display = get_display
                   ? get_display(EGL_PLATFORM_GBM_KHR, g->gbm, nullptr)
                   : EGL_NO_DISPLAY;
  if (g->display == EGL_NO_DISPLAY ||
      !eglInitialize(g->display, nullptr, nullptr)) {
    g->display = EGL_NO_DISPLAY;
    *error = "no EGL on GBM on " + node;
    return nullptr;
  }
  const char* extensions = eglQueryString(g->display, EGL_EXTENSIONS);
  if (!HasExtension(extensions, "EGL_EXT_image_dma_buf_import_modifiers") ||
      !HasExtension(extensions, "EGL_KHR_no_config_context") ||
      !HasExtension(extensions, "EGL_KHR_surfaceless_context")) {
    *error = "EGL on " + node + " can't import dmabufs without a surface";
    return nullptr;
  }
#ifdef OC_COMPOSITOR_TESTING
  if (const char* v = getenv("OC_TEST_READBACK_DELAY_MS"))
    g->test_delay_ms = atoi(v);
  if (const char* v = getenv("OC_TEST_READBACK_FAIL")) {
    std::string plan = v;
    for (size_t at = 0; at <= plan.size();) {
      size_t comma = std::min(plan.find(',', at), plan.size());
      g->test_plan.push_back(plan.substr(at, comma - at));
      at = comma + 1;
    }
  }
  if (const char* v = getenv("OC_TEST_RECREATE_FAIL"))
    g->test_recreate_failures = atoi(v);
  if (const char* v = getenv("OC_TEST_GPU_MAX_SIZE"))
    g->test_max_size = atoi(v);
#endif
  eglBindAPI(EGL_OPENGL_ES_API);
  g->context = CreateContext(g.get());
  if (g->context == EGL_NO_CONTEXT) {
    *error = "no GLES context on " + node;
    return nullptr;
  }
  std::vector<GpuFormat> formats = QueryFormats(g.get(), external);
  if (formats.empty()) {
    *error = "no dmabuf formats to offer on " + node;
    return nullptr;
  }
  g->wake_fd = eventfd(0, EFD_CLOEXEC | EFD_NONBLOCK);
  if (g->wake_fd < 0) {
    *error = std::string("eventfd: ") + strerror(errno);
    return nullptr;
  }

  std::unique_ptr<Gpu> gpu(new Gpu());
  gpu->shared_ = g;
  gpu->device_ = st.st_rdev;
  gpu->node_ = node;
  gpu->formats_ = std::move(formats);
  std::thread(Worker, g).detach();  // joined by waiting for `exited`
  std::unique_lock<std::mutex> hold(g->lock);
  g->wake.wait(hold, [&] { return g->started; });
  if (!g->start_ok) {
    *error = "the read-back context on " + node + ": " + g->start_error;
    hold.unlock();
    return nullptr;  // ~Gpu waits for the worker to exit
  }
  gpu->renderer_ = g->renderer;
  gpu->max_size_ = g->max_size;
  gpu->sees_resets_ = g->reset_status;
  return gpu;
}

Gpu::~Gpu() {
  std::shared_ptr<GpuShared> g = shared_;
  std::unique_lock<std::mutex> hold(g->lock);
  g->quit = true;
  g->wake.notify_all();
  if (!g->wake.wait_for(hold, kStopWait, [&] { return g->exited; }))
    g_warning("[compositor] the read-back worker is still busy; it is left "
              "to finish alone");
  // Whoever drops the last reference (we, or a worker still busy) frees
  // EGL, GBM and the files.
}

const GpuFormat* Gpu::Find(uint32_t format, uint64_t modifier) const {
  for (const GpuFormat& f : formats_)
    if (f.format == format && f.modifier == modifier)
      return &f;
  return nullptr;
}

uint64_t Gpu::ReadBack(std::shared_ptr<const Dmabuf> buffer, int client) {
  const uint64_t id = next_job_++;
  {
    std::lock_guard<std::mutex> hold(shared_->lock);
    shared_->jobs.push_back({id, client, std::move(buffer)});
  }
  shared_->wake.notify_all();
  return id;
}

void Gpu::Cancel(uint64_t job) {
  std::lock_guard<std::mutex> hold(shared_->lock);
  auto& jobs = shared_->jobs;
  jobs.erase(std::remove_if(jobs.begin(), jobs.end(),
                            [&](const Job& j) { return j.id == job; }),
             jobs.end());
}

void Gpu::CancelClient(int client) {
  std::lock_guard<std::mutex> hold(shared_->lock);
  auto& jobs = shared_->jobs;
  jobs.erase(std::remove_if(jobs.begin(), jobs.end(),
                            [&](const Job& j) { return j.client == client; }),
             jobs.end());
}

int Gpu::wake_fd() const {
  return shared_->wake_fd;
}

std::vector<ReadBackResult> Gpu::TakeResults() {
  uint64_t count;
  while (read(shared_->wake_fd, &count, sizeof(count)) > 0) {
  }
  std::vector<ReadBackResult> out;
  std::lock_guard<std::mutex> hold(shared_->lock);
  out.swap(shared_->results);
  return out;
}

}  // namespace oc
