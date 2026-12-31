// The compositor tests' GPU client: pages drawn into dmabufs made with GBM,
// on plain libwayland-client, well-behaved or hostile, one way per run.
//
// usage: oc_compositor_gpu_client MODE AREA [NODE]   (WAYLAND_SOCKET set)
//   The buffers are made on the render node the compositor's dmabuf feedback
//   names as its main device, or on NODE (a /dev/dri/renderD* path) if given:
//   a helper that ignores the feedback, on another GPU.
//
// Well-behaved:
//   globals      prints "GLOBAL <interface>" for each global, then "GLOBALS"
//   feedback     prints the default feedback: "MAIN_DEVICE <major>:<minor>",
//                "TABLE <entries>", "LINEAR_ARGB <0|1>", "TRANCHES <n>"
//   page         a page in AREA: 5 commits of 64x32 linear ARGB8888 buffers
//                (top half B,G,R = 10,20,30; bottom half 10,20,200), each
//                after the previous one's frame callback; "COMMITTED 5"
//   page-tiled   the same, with the modifiers the compositor offers (the
//                driver picks one), filled through gbm_bo_map
//   page-big     3 commits of 3840x2160 linear buffers, each column its own
//                colour: B,G = x >> 8, x & 255; R = 30 (top half) or 200.
//                Each waits for the release of the one before too: a read-
//                back this large can take longer than the 100 ms after which
//                frame callbacks go out anyway, and a commit made then would
//                be held, and replaced by the next
//   page-WxH     the same with WxH buffers
//   page-count   12 commits of 64x32 linear buffers, each after the previous
//                one's frame callback, the whole of commit i (from 1) in
//                B,G,R = 10,20,20*i; "COMMITTED 12"
//   page-serial  5 commits like page-count's, each once the previous buffer
//                is released (so none is ever held or replaced: every
//                commit is one read-back); "COMMITTED 5"
// Hostile (the compositor must drop the client and go on):
//   bad-modifier a modifier it never offered
//   huge         a 20000x20000 buffer
//   claim-WxH    a WxH buffer, claimed over a 64x32 one's memory
//   plane-gap    planes 0 and 2 of a one-plane format
//   plane-index  plane 7
//   plane-twice  plane 0 added twice
//   stride-lie   a stride that runs past the end of the dmabuf
//   offset-lie   an offset past the end of the dmabuf
//   not-dmabuf   a memfd given as a plane
//   fd-flood     160 planes held in unused params objects
// Hostile but legal (the compositor must go on, without a crash):
//   destroy-inflight  commits a 3840x2160 buffer and destroys it at once
//   surface-inflight  commits one and destroys its surface at once
//   exit-inflight     commits one and exits at once
//   import-fail       a linear buffer given with a tiled modifier it offers
//   unmap-inflight    6 rounds of: commit a 64x32 buffer, unmap the page
//                     (a null attach) 20 ms later, once its read-back has
//                     begun, wait 250 ms, map it again; so each read-back's
//                     result comes after its unmap (with the read-backs
//                     slowed by OC_TEST_READBACK_DELAY_MS)
//   unmap-importfail  the same with import-fail's buffers
//   unmap-burst       20 rounds unmapped at once, with no wait, then
//                     "BURST DONE"
//
// Exit 0 once the compositor drops the connection (or at once, for globals
// and feedback), 3 if the GPU or the dmabuf global is missing, 64 on bad
// usage; SIGALRM after 30 s.
#define _GNU_SOURCE
#include <drm_fourcc.h>
#include <errno.h>
#include <fcntl.h>
#include <gbm.h>
#include <stdarg.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <sys/sysmacros.h>
#include <unistd.h>
#include <wayland-client.h>
#include <xf86drm.h>

#include "linux-dmabuf-v1-client-protocol.h"
#include "xdg-shell-client-protocol.h"

static struct wl_compositor* compositor;
static struct xdg_wm_base* wm;
static struct zwp_linux_dmabuf_v1* dmabuf;
static int list_globals;

static void say(const char* fmt, ...) __attribute__((format(printf, 1, 2)));
static void say(const char* fmt, ...) {
  va_list args;
  va_start(args, fmt);
  vprintf(fmt, args);
  va_end(args);
  printf("\n");
  fflush(stdout);
}

// The compositor dropped the connection: says why (errno, and the protocol
// error's code and interface if it sent one) and exits 0.
static void disconnected(struct wl_display* display) {
  const struct wl_interface* iface = NULL;
  uint32_t code = 0;
  if (wl_display_get_error(display) == EPROTO)
    code = wl_display_get_protocol_error(display, &iface, NULL);
  say("DISCONNECTED error %d code %u on %s", wl_display_get_error(display),
      code, iface ? iface->name : "-");
  exit(0);
}

static void global(void* data,
                   struct wl_registry* registry,
                   uint32_t name,
                   const char* interface,
                   uint32_t version) {
  if (list_globals)
    say("GLOBAL %s", interface);
  if (strcmp(interface, "wl_compositor") == 0)
    compositor = wl_registry_bind(registry, name, &wl_compositor_interface, 4);
  else if (strcmp(interface, "xdg_wm_base") == 0)
    wm = wl_registry_bind(registry, name, &xdg_wm_base_interface, 3);
  else if (strcmp(interface, "zwp_linux_dmabuf_v1") == 0 && version >= 4)
    dmabuf = wl_registry_bind(registry, name, &zwp_linux_dmabuf_v1_interface,
                              4);
}
static void global_remove(void* data, struct wl_registry* r, uint32_t name) {}
static const struct wl_registry_listener registry_listener = {global,
                                                              global_remove};

// ---------------------------------------------------------------------------
// Feedback

struct Entry {
  uint32_t format, pad;
  uint64_t modifier;
};
static struct Entry* table;
static size_t table_size;  // entries
static dev_t main_device;
static int have_main_device, tranches, feedback_done;

static void fb_done(void* d, struct zwp_linux_dmabuf_feedback_v1* f) {
  feedback_done = 1;
}
static void fb_table(void* d,
                     struct zwp_linux_dmabuf_feedback_v1* f,
                     int32_t fd,
                     uint32_t size) {
  void* p = mmap(NULL, size, PROT_READ, MAP_PRIVATE, fd, 0);
  close(fd);
  if (p == MAP_FAILED)
    return;
  table = malloc(size);
  memcpy(table, p, size);
  table_size = size / sizeof(struct Entry);
  munmap(p, size);
}
static void fb_main_device(void* d,
                           struct zwp_linux_dmabuf_feedback_v1* f,
                           struct wl_array* device) {
  if (device->size == sizeof(dev_t)) {
    memcpy(&main_device, device->data, sizeof(dev_t));
    have_main_device = 1;
  }
}
static void fb_tranche_done(void* d, struct zwp_linux_dmabuf_feedback_v1* f) {
  tranches++;
}
static void fb_tranche_target(void* d,
                              struct zwp_linux_dmabuf_feedback_v1* f,
                              struct wl_array* device) {}
static void fb_tranche_formats(void* d,
                               struct zwp_linux_dmabuf_feedback_v1* f,
                               struct wl_array* indices) {}
static void fb_tranche_flags(void* d,
                             struct zwp_linux_dmabuf_feedback_v1* f,
                             uint32_t flags) {}
static const struct zwp_linux_dmabuf_feedback_v1_listener fb_listener = {
    .done = fb_done,
    .format_table = fb_table,
    .main_device = fb_main_device,
    .tranche_done = fb_tranche_done,
    .tranche_target_device = fb_tranche_target,
    .tranche_formats = fb_tranche_formats,
    .tranche_flags = fb_tranche_flags};

static void read_feedback(struct wl_display* display) {
  struct zwp_linux_dmabuf_feedback_v1* f =
      zwp_linux_dmabuf_v1_get_default_feedback(dmabuf);
  zwp_linux_dmabuf_feedback_v1_add_listener(f, &fb_listener, NULL);
  while (!feedback_done)
    if (wl_display_dispatch(display) < 0)
      exit(3);
  zwp_linux_dmabuf_feedback_v1_destroy(f);
}

static int offered(uint32_t format, uint64_t modifier) {
  for (size_t i = 0; i < table_size; i++)
    if (table[i].format == format && table[i].modifier == modifier)
      return 1;
  return 0;
}

// ---------------------------------------------------------------------------
// Pages

static uint32_t last_configure;
static void xs_configure(void* data, struct xdg_surface* s, uint32_t serial) {
  last_configure = serial;
}
static const struct xdg_surface_listener xs_listener = {xs_configure};
static void tl_configure(void* d,
                         struct xdg_toplevel* t,
                         int32_t w,
                         int32_t h,
                         struct wl_array* states) {}
static void tl_close(void* d, struct xdg_toplevel* t) {}
static const struct xdg_toplevel_listener tl_listener = {
    .configure = tl_configure,
    .close = tl_close};

static int callback_done;
static void frame_done(void* data, struct wl_callback* cb, uint32_t time) {
  callback_done = 1;
  wl_callback_destroy(cb);
}
static const struct wl_callback_listener frame_listener = {frame_done};

static int releases;
static int say_releases;  // page-count: "RELEASED <n>" on each release
static void buffer_release(void* data, struct wl_buffer* b) {
  releases++;
  if (say_releases)
    say("RELEASED %d", releases);
}
static const struct wl_buffer_listener buffer_listener = {buffer_release};

static struct xdg_surface* page_xs;
static struct xdg_toplevel* page_top;

static struct wl_surface* make_page(struct wl_display* display,
                                    const char* area) {
  char app_id[64];
  snprintf(app_id, sizeof(app_id), "opencord-area-%s", area);
  struct wl_surface* s = wl_compositor_create_surface(compositor);
  page_xs = xdg_wm_base_get_xdg_surface(wm, s);
  xdg_surface_add_listener(page_xs, &xs_listener, NULL);
  page_top = xdg_surface_get_toplevel(page_xs);
  xdg_toplevel_add_listener(page_top, &tl_listener, NULL);
  xdg_toplevel_set_app_id(page_top, app_id);
  wl_surface_commit(s);
  wl_display_roundtrip(display);
  xdg_surface_ack_configure(page_xs, last_configure);
  return s;
}

static void wait_callback(struct wl_display* display) {
  while (!callback_done)
    if (wl_display_dispatch(display) < 0)
      disconnected(display);
}

// ---------------------------------------------------------------------------
// Buffers

static struct gbm_device* gbm;

static void open_gpu(const char* node) {
  char path[256];
  if (!node) {
    drmDevicePtr device = NULL;
    if (!have_main_device ||
        drmGetDeviceFromDevId(main_device, 0, &device) != 0 ||
        !(device->available_nodes & (1 << DRM_NODE_RENDER))) {
      say("NO MAIN DEVICE NODE");
      exit(3);
    }
    snprintf(path, sizeof(path), "%s", device->nodes[DRM_NODE_RENDER]);
    drmFreeDevice(&device);
    node = path;
  }
  int fd = open(node, O_RDWR | O_CLOEXEC);
  gbm = fd >= 0 ? gbm_create_device(fd) : NULL;
  if (!gbm) {
    say("NO GBM on %s", node);
    exit(3);
  }
  say("GPU %s (%s)", node, gbm_device_get_backend_name(gbm));
}

// The test picture: top half B,G,R,A = 10,20,30,255; bottom 10,20,200,255.
// `columns`: B,G = x >> 8, x & 255 instead. `red` > 0: R = red everywhere.
static void fill_with(struct gbm_bo* bo, int w, int h, int columns, int red) {
  uint32_t stride = 0;
  void* data = NULL;
  uint8_t* p =
      gbm_bo_map(bo, 0, 0, w, h, GBM_BO_TRANSFER_WRITE, &stride, &data);
  if (!p) {
    say("MAP FAILED");
    return;
  }
  for (int y = 0; y < h; y++) {
    uint8_t* row = p + (size_t)y * stride;
    for (int x = 0; x < w; x++) {
      row[x * 4 + 0] = columns ? (uint8_t)(x >> 8) : 10;
      row[x * 4 + 1] = columns ? (uint8_t)(x & 255) : 20;
      row[x * 4 + 2] = red > 0 ? red : y < h / 2 ? 30 : 200;
      row[x * 4 + 3] = 255;
    }
  }
  gbm_bo_unmap(bo, data);
}

static void fill(struct gbm_bo* bo, int w, int h) {
  fill_with(bo, w, h, w > 256, 0);
}

static struct gbm_bo* make_bo(int w, int h, int tiled) {
  struct gbm_bo* bo = NULL;
  if (tiled) {
    uint64_t mods[64];
    unsigned n = 0;
    for (size_t i = 0; i < table_size && n < 64; i++)
      if (table[i].format == DRM_FORMAT_ARGB8888)
        mods[n++] = table[i].modifier;
    bo = gbm_bo_create_with_modifiers2(gbm, w, h, GBM_FORMAT_ARGB8888, mods,
                                       n, GBM_BO_USE_RENDERING);
  } else {
    uint64_t linear = DRM_FORMAT_MOD_LINEAR;
    bo = gbm_bo_create_with_modifiers2(gbm, w, h, GBM_FORMAT_ARGB8888,
                                       &linear, 1, GBM_BO_USE_RENDERING);
    if (!bo)
      bo = gbm_bo_create(gbm, w, h, GBM_FORMAT_ARGB8888, GBM_BO_USE_LINEAR);
  }
  if (!bo) {
    say("NO BO %dx%d", w, h);
    exit(3);
  }
  return bo;
}

// A wl_buffer of `bo`, through create (with `created`) or create_immed.
static struct wl_buffer* created_buffer;
static void params_created(void* d,
                           struct zwp_linux_buffer_params_v1* p,
                           struct wl_buffer* b) {
  created_buffer = b;
}
static void params_failed(void* d, struct zwp_linux_buffer_params_v1* p) {
  say("CREATE FAILED");
  exit(0);
}
static const struct zwp_linux_buffer_params_v1_listener params_listener = {
    params_created, params_failed};

static struct wl_buffer* wrap(struct wl_display* display,
                              struct gbm_bo* bo,
                              int immed) {
  uint64_t mod = gbm_bo_get_modifier(bo);
  int planes = gbm_bo_get_plane_count(bo);
  struct zwp_linux_buffer_params_v1* params =
      zwp_linux_dmabuf_v1_create_params(dmabuf);
  for (int i = 0; i < planes; i++) {
    int fd = gbm_bo_get_fd_for_plane(bo, i);
    zwp_linux_buffer_params_v1_add(params, fd, i, gbm_bo_get_offset(bo, i),
                                   gbm_bo_get_stride_for_plane(bo, i),
                                   mod >> 32, mod & 0xffffffff);
    close(fd);
  }
  struct wl_buffer* b = NULL;
  if (immed) {
    b = zwp_linux_buffer_params_v1_create_immed(
        params, gbm_bo_get_width(bo), gbm_bo_get_height(bo),
        DRM_FORMAT_ARGB8888, 0);
  } else {
    created_buffer = NULL;
    zwp_linux_buffer_params_v1_add_listener(params, &params_listener, NULL);
    zwp_linux_buffer_params_v1_create(params, gbm_bo_get_width(bo),
                                      gbm_bo_get_height(bo),
                                      DRM_FORMAT_ARGB8888, 0);
    while (!created_buffer)
      if (wl_display_dispatch(display) < 0)
        disconnected(display);
    b = created_buffer;
  }
  zwp_linux_buffer_params_v1_destroy(params);
  wl_buffer_add_listener(b, &buffer_listener, NULL);
  say("BUFFER %dx%d modifier=0x%llx planes=%d", gbm_bo_get_width(bo),
      gbm_bo_get_height(bo), (unsigned long long)mod, planes);
  return b;
}

static void page(struct wl_display* display,
                 const char* area,
                 int w,
                 int h,
                 int tiled,
                 int commits,
                 int wait_release) {
  struct wl_surface* s = make_page(display, area);
  struct gbm_bo* bo[2];
  struct wl_buffer* b[2];
  for (int i = 0; i < 2; i++) {
    bo[i] = make_bo(w, h, tiled);
    fill(bo[i], w, h);
    b[i] = wrap(display, bo[i], i);  // one through create, one immed
  }
  for (int i = 0; i < commits; i++) {
    callback_done = 0;
    wl_callback_add_listener(wl_surface_frame(s), &frame_listener, NULL);
    wl_surface_attach(s, b[i % 2], 0, 0);
    wl_surface_commit(s);
    wait_callback(display);
    while (wait_release && releases <= i)
      if (wl_display_dispatch(display) < 0)
        disconnected(display);
  }
  wl_display_roundtrip(display);
  say("COMMITTED %d RELEASES %d", commits, releases);
}

// `commits` buffers, each its own colour (R = 20 * its number), each sent
// once the one before is released.
static void page_serial(struct wl_display* display,
                        const char* area,
                        int commits) {
  struct wl_surface* s = make_page(display, area);
  for (int i = 1; i <= commits; i++) {
    struct gbm_bo* bo = make_bo(64, 32, 0);
    fill_with(bo, 64, 32, 0, 20 * i);
    struct wl_buffer* b = wrap(display, bo, 1);
    wl_surface_attach(s, b, 0, 0);
    wl_surface_commit(s);
    while (releases < i)
      if (wl_display_dispatch(display) < 0)
        disconnected(display);
  }
  say("COMMITTED %d RELEASES %d", commits, releases);
}

// `commits` buffers, each its own colour (R = 20 * its number), each sent
// after the previous one's frame callback.
static void page_count(struct wl_display* display,
                       const char* area,
                       int commits) {
  struct wl_surface* s = make_page(display, area);
  say_releases = 1;
  for (int i = 1; i <= commits; i++) {
    struct gbm_bo* bo = make_bo(64, 32, 0);
    fill_with(bo, 64, 32, 0, 20 * i);
    struct wl_buffer* b = wrap(display, bo, 1);
    callback_done = 0;
    wl_callback_add_listener(wl_surface_frame(s), &frame_listener, NULL);
    wl_surface_attach(s, b, 0, 0);
    wl_surface_commit(s);
    wait_callback(display);
  }
  wl_display_roundtrip(display);
  say("COMMITTED %d RELEASES %d", commits, releases);
}

// ---------------------------------------------------------------------------
// Hostile

// One plane of a linear 64x32 buffer: its fd, stride and dmabuf size.
static int plane_fd(uint32_t* stride, int64_t* size) {
  struct gbm_bo* bo = make_bo(64, 32, 0);
  int fd = gbm_bo_get_fd(bo);
  *stride = gbm_bo_get_stride(bo);
  *size = lseek(fd, 0, SEEK_END);
  return fd;
}

static void add(struct zwp_linux_buffer_params_v1* p,
                int fd,
                uint32_t plane,
                uint32_t offset,
                uint32_t stride,
                uint64_t mod) {
  zwp_linux_buffer_params_v1_add(p, fd, plane, offset, stride, mod >> 32,
                                 mod & 0xffffffff);
}

// The tiled modifier import-fail gives its linear buffer, or
// DRM_FORMAT_MOD_INVALID if none is offered.
static uint64_t mismatched_tiling(void) {
  const uint64_t one_plane[] = {I915_FORMAT_MOD_X_TILED,
                                I915_FORMAT_MOD_Y_TILED,
                                I915_FORMAT_MOD_4_TILED};
  uint64_t tiled = DRM_FORMAT_MOD_INVALID;
  for (int k = 2; k >= 0; k--)
    if (offered(DRM_FORMAT_ARGB8888, one_plane[k]))
      tiled = one_plane[k];
  return tiled;
}

// A 64x32 buffer: linear and filled, or (`import_fail`) one the driver
// won't import, as import-fail makes.
static struct wl_buffer* small_buffer(struct wl_display* display,
                                      int import_fail) {
  if (!import_fail) {
    struct gbm_bo* bo = make_bo(64, 32, 0);
    fill(bo, 64, 32);
    return wrap(display, bo, 1);
  }
  uint32_t stride;
  int64_t size;
  const uint64_t tiled = mismatched_tiling();
  int fd = plane_fd(&stride, &size);
  struct zwp_linux_buffer_params_v1* p =
      zwp_linux_dmabuf_v1_create_params(dmabuf);
  zwp_linux_buffer_params_v1_add(p, fd, 0, 0, stride, tiled >> 32,
                                 tiled & 0xffffffff);
  close(fd);
  struct wl_buffer* b = zwp_linux_buffer_params_v1_create_immed(
      p, 64, 32, DRM_FORMAT_ARGB8888, 0);
  zwp_linux_buffer_params_v1_destroy(p);
  return b;
}

// Commits a buffer and unmaps the page `settle_ms` later, `rounds` times;
// between rounds waits `wait_ms` and maps it again (an empty commit, a
// configure).
static void unmap_inflight(struct wl_display* display,
                           const char* area,
                           int import_fail,
                           int rounds,
                           int settle_ms,
                           int wait_ms) {
  if (import_fail && mismatched_tiling() == DRM_FORMAT_MOD_INVALID) {
    say("NO TILED MODIFIER");
    return;
  }
  struct wl_surface* s = make_page(display, area);
  for (int i = 1; i <= rounds; i++) {
    struct wl_buffer* b = small_buffer(display, import_fail);
    wl_surface_attach(s, b, 0, 0);
    wl_surface_commit(s);
    if (settle_ms > 0) {
      if (wl_display_roundtrip(display) < 0)
        disconnected(display);
      usleep(settle_ms * 1000);
    }
    wl_surface_attach(s, NULL, 0, 0);
    wl_surface_commit(s);
    if (wl_display_roundtrip(display) < 0)
      disconnected(display);
    say("ROUND %d", i);
    for (int t = 0; t < wait_ms; t += 10) {
      usleep(10000);
      if (wl_display_roundtrip(display) < 0)
        disconnected(display);
    }
    wl_surface_commit(s);  // mapped again from scratch
    if (wl_display_roundtrip(display) < 0)
      disconnected(display);
    xdg_surface_ack_configure(page_xs, last_configure);
  }
  say("ROUNDS DONE");
}

static int hostile(struct wl_display* display,
                   const char* mode,
                   const char* area) {
  uint32_t stride;
  int64_t size;
  const uint64_t linear = DRM_FORMAT_MOD_LINEAR;
  struct zwp_linux_buffer_params_v1* p =
      zwp_linux_dmabuf_v1_create_params(dmabuf);
  int w = 64, h = 32;
  if (strcmp(mode, "bad-modifier") == 0) {
    int fd = plane_fd(&stride, &size);
    add(p, fd, 0, 0, stride, 0x00ffffffffffffULL);
  } else if (strcmp(mode, "huge") == 0) {
    int fd = plane_fd(&stride, &size);
    add(p, fd, 0, 0, stride, linear);
    w = h = 20000;
  } else if (sscanf(mode, "claim-%dx%d", &w, &h) == 2) {
    int fd = plane_fd(&stride, &size);
    add(p, fd, 0, 0, w * 4, linear);
  } else if (strcmp(mode, "plane-gap") == 0) {
    int fd = plane_fd(&stride, &size);
    add(p, fd, 0, 0, stride, linear);
    add(p, fd, 2, 0, stride, linear);
  } else if (strcmp(mode, "plane-index") == 0) {
    int fd = plane_fd(&stride, &size);
    add(p, fd, 7, 0, stride, linear);
  } else if (strcmp(mode, "plane-twice") == 0) {
    int fd = plane_fd(&stride, &size);
    add(p, fd, 0, 0, stride, linear);
    add(p, fd, 0, 0, stride, linear);
  } else if (strcmp(mode, "stride-lie") == 0) {
    int fd = plane_fd(&stride, &size);
    add(p, fd, 0, 0, 1 << 20, linear);
  } else if (strcmp(mode, "offset-lie") == 0) {
    int fd = plane_fd(&stride, &size);
    add(p, fd, 0, (uint32_t)size + 4096, stride, linear);
  } else if (strcmp(mode, "not-dmabuf") == 0) {
    int fd = memfd_create("not-a-dmabuf", MFD_CLOEXEC);
    if (ftruncate(fd, 64 * 32 * 4) != 0)
      exit(64);
    add(p, fd, 0, 0, 256, linear);
  } else if (strcmp(mode, "fd-flood") == 0) {
    int fd = plane_fd(&stride, &size);
    for (int i = 0; i < 40; i++) {
      struct zwp_linux_buffer_params_v1* q =
          zwp_linux_dmabuf_v1_create_params(dmabuf);
      for (int plane = 0; plane < 4; plane++)
        add(q, fd, plane, 0, stride, linear);
      wl_display_flush(display);
    }
    say("FLOODED");
    return 1;
  } else if (strcmp(mode, "unmap-inflight") == 0 ||
             strcmp(mode, "unmap-importfail") == 0) {
    zwp_linux_buffer_params_v1_destroy(p);
    unmap_inflight(display, area, strcmp(mode, "unmap-importfail") == 0, 6,
                   20, 250);
    return 1;
  } else if (strcmp(mode, "unmap-burst") == 0) {
    zwp_linux_buffer_params_v1_destroy(p);
    unmap_inflight(display, area, 0, 20, 0, 0);
    say("BURST DONE");
    return 1;
  } else if (strcmp(mode, "import-fail") == 0) {
    // A tiled modifier it offers, on a linear buffer whose stride doesn't
    // fit that tiling (X tiles are 512 bytes wide; the stride is 256): it
    // passes the compositor's checks, and the driver refuses to import it.
    const uint64_t one_plane[] = {I915_FORMAT_MOD_X_TILED,
                                  I915_FORMAT_MOD_Y_TILED,
                                  I915_FORMAT_MOD_4_TILED};
    uint64_t tiled = DRM_FORMAT_MOD_INVALID;
    for (int k = 2; k >= 0; k--)
      if (offered(DRM_FORMAT_ARGB8888, one_plane[k]))
        tiled = one_plane[k];
    if (tiled == DRM_FORMAT_MOD_INVALID) {
      say("NO TILED MODIFIER");
      return 1;
    }
    struct wl_surface* s = make_page(display, area);
    int fd = plane_fd(&stride, &size);
    add(p, fd, 0, 0, stride, tiled);
    struct wl_buffer* b = zwp_linux_buffer_params_v1_create_immed(
        p, w, h, DRM_FORMAT_ARGB8888, 0);
    wl_surface_attach(s, b, 0, 0);
    wl_surface_commit(s);
    wl_display_roundtrip(display);
    say("COMMITTED modifier=0x%llx", (unsigned long long)tiled);
    return 1;
  } else if (strcmp(mode, "destroy-inflight") == 0 ||
             strcmp(mode, "surface-inflight") == 0 ||
             strcmp(mode, "exit-inflight") == 0) {
    zwp_linux_buffer_params_v1_destroy(p);
    struct wl_surface* s = make_page(display, area);
    struct gbm_bo* bo = make_bo(3840, 2160, 0);
    struct wl_buffer* b = wrap(display, bo, 1);
    wl_display_roundtrip(display);
    wl_surface_attach(s, b, 0, 0);
    wl_surface_commit(s);
    if (strcmp(mode, "exit-inflight") == 0) {
      wl_display_flush(display);
      _exit(0);
    }
    if (strcmp(mode, "destroy-inflight") == 0) {
      wl_buffer_destroy(b);
    } else {
      xdg_toplevel_destroy(page_top);
      xdg_surface_destroy(page_xs);
      wl_surface_destroy(s);
    }
    wl_display_roundtrip(display);
    say("DESTROYED");
    return 1;
  } else {
    return 0;
  }
  if (!zwp_linux_buffer_params_v1_create_immed(p, w, h, DRM_FORMAT_ARGB8888,
                                               0))
    exit(64);
  wl_display_roundtrip(display);
  say("SENT");
  return 1;
}

int main(int argc, char** argv) {
  if (argc != 3 && argc != 4) {
    fprintf(stderr, "usage: %s MODE AREA [NODE]\n", argv[0]);
    return 64;
  }
  const char* mode = argv[1];
  const char* area = argv[2];
  const char* node = argc == 4 ? argv[3] : NULL;
  alarm(30);
  list_globals = strcmp(mode, "globals") == 0;
  struct wl_display* display = wl_display_connect(NULL);
  if (!display) {
    fprintf(stderr, "gpu client: no connection\n");
    return 64;
  }
  struct wl_registry* registry = wl_display_get_registry(display);
  wl_registry_add_listener(registry, &registry_listener, NULL);
  wl_display_roundtrip(display);
  if (list_globals) {
    say("GLOBALS");
    return 0;
  }
  if (!compositor || !wm) {
    fprintf(stderr, "gpu client: globals missing\n");
    return 64;
  }
  if (!dmabuf) {
    say("NO DMABUF");
    return 3;
  }
  read_feedback(display);
  if (strcmp(mode, "feedback") == 0) {
    int linear_argb = offered(DRM_FORMAT_ARGB8888, DRM_FORMAT_MOD_LINEAR);
    say("MAIN_DEVICE %u:%u", major(main_device), minor(main_device));
    say("TABLE %zu", table_size);
    say("LINEAR_ARGB %d", linear_argb);
    say("TRANCHES %d", tranches);
    return 0;
  }
  open_gpu(node);
  int w, h;
  if (strcmp(mode, "page") == 0)
    page(display, area, 64, 32, 0, 5, 0);
  else if (strcmp(mode, "page-tiled") == 0)
    page(display, area, 64, 32, 1, 5, 0);
  else if (strcmp(mode, "page-big") == 0)
    page(display, area, 3840, 2160, 0, 3, 1);
  else if (sscanf(mode, "page-%dx%d", &w, &h) == 2)
    page(display, area, w, h, 0, 3, 1);
  else if (strcmp(mode, "page-count") == 0)
    page_count(display, area, 12);
  else if (strcmp(mode, "page-serial") == 0)
    page_serial(display, area, 5);
  else if (!hostile(display, mode, area)) {
    fprintf(stderr, "gpu client: unknown mode %s\n", mode);
    return 64;
  }
  while (wl_display_roundtrip(display) >= 0)
    usleep(10000);
  disconnected(display);
  return 0;
}
