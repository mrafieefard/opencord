// A client that misbehaves on purpose, one way per run, on plain
// libwayland-client. The compositor must disconnect it and go on.
//
// usage: oc_compositor_hostile_client MODE   (WAYLAND_SOCKET set)
// MODE: surfaces popups big-buffer big-pool destroyed-object bad-version
//       destroy-mid-commit close-mid-request garbage object-flood
//       flood (legal: a page in area 99 commits 300 frames without waiting)
//       stale (legal: area 98 commits A, then B with a frame callback, waits
//              for it, then commits C)
//
// Exit 0 once the compositor has dropped the connection, killed by SIGALRM
// if it never does (20 s), 64 on bad usage. Requests the library can't express
// (a request on a destroyed object, a cut message, garbage) are written to the
// socket as raw wire bytes, after flushing what libwayland has queued.
#define _GNU_SOURCE
#include <errno.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <unistd.h>
#include <wayland-client.h>

#include "xdg-shell-client-protocol.h"

// Limits::max_shm_bytes and max_buffer_pixels in oc_compositor.h.
#define MAX_SHM_BYTES (128 << 20)
#define MAX_BUFFER_PIXELS 16000000

static struct wl_compositor* compositor;
static struct wl_shm* shm;
static struct xdg_wm_base* wm;
static uint32_t compositor_name, compositor_version;

static void global(void* data,
                   struct wl_registry* registry,
                   uint32_t name,
                   const char* interface,
                   uint32_t version) {
  const char* mode = data;
  if (strcmp(interface, "wl_compositor") == 0) {
    compositor_name = name;
    compositor_version = version;
    if (strcmp(mode, "bad-version") != 0)
      compositor =
          wl_registry_bind(registry, name, &wl_compositor_interface, 4);
  } else if (strcmp(interface, "wl_shm") == 0) {
    shm = wl_registry_bind(registry, name, &wl_shm_interface, 1);
  } else if (strcmp(interface, "xdg_wm_base") == 0) {
    wm = wl_registry_bind(registry, name, &xdg_wm_base_interface, 3);
  }
}
static void global_remove(void* data, struct wl_registry* r, uint32_t name) {}
static const struct wl_registry_listener registry_listener = {global,
                                                              global_remove};

static uint32_t last_configure;
static void xs_configure(void* data, struct xdg_surface* s, uint32_t serial) {
  last_configure = serial;
}
static const struct xdg_surface_listener xs_listener = {xs_configure};

static int callback_done;
static void frame_done(void* data, struct wl_callback* cb, uint32_t time) {
  callback_done = 1;
  wl_callback_destroy(cb);
}
static const struct wl_callback_listener frame_listener = {frame_done};

static void raw_write(struct wl_display* display,
                      const void* bytes,
                      size_t size) {
  wl_display_flush(display);
  if (write(wl_display_get_fd(display), bytes, size) != (ssize_t)size)
    fprintf(stderr, "hostile: raw write: %s\n", strerror(errno));
}

static struct wl_shm_pool* make_pool(int64_t size) {
  int fd = memfd_create("hostile", MFD_CLOEXEC);
  if (fd < 0 || ftruncate(fd, size) != 0) {
    perror("hostile: memfd");
    exit(64);
  }
  struct wl_shm_pool* pool = wl_shm_create_pool(shm, fd, (int32_t)size);
  close(fd);
  return pool;
}

static struct xdg_surface* make_toplevel(struct wl_display* display,
                                         struct wl_surface** surface,
                                         const char* app_id) {
  *surface = wl_compositor_create_surface(compositor);
  struct xdg_surface* xs = xdg_wm_base_get_xdg_surface(wm, *surface);
  xdg_surface_add_listener(xs, &xs_listener, NULL);
  struct xdg_toplevel* top = xdg_surface_get_toplevel(xs);
  xdg_toplevel_set_app_id(top, app_id);
  wl_surface_commit(*surface);
  wl_display_roundtrip(display);
  xdg_surface_ack_configure(xs, last_configure);
  return xs;
}

static void misbehave(struct wl_display* display, const char* mode) {
  if (strcmp(mode, "surfaces") == 0) {
    for (int i = 0; i < 64; i++)
      wl_compositor_create_surface(compositor);
  } else if (strcmp(mode, "popups") == 0) {
    struct wl_surface* parent_surface;
    struct xdg_surface* parent =
        make_toplevel(display, &parent_surface, "hostile");
    for (int i = 0; i < 10; i++) {  // 11 surfaces: under max_surfaces
      struct xdg_positioner* p = xdg_wm_base_create_positioner(wm);
      xdg_positioner_set_size(p, 10, 10);
      xdg_positioner_set_anchor_rect(p, 0, 0, 1, 1);
      struct wl_surface* s = wl_compositor_create_surface(compositor);
      struct xdg_surface* xs = xdg_wm_base_get_xdg_surface(wm, s);
      xdg_surface_get_popup(xs, parent, p);
      wl_surface_commit(s);
    }
  } else if (strcmp(mode, "big-buffer") == 0) {
    // The pool is under max_shm_bytes; the buffer is over max_buffer_pixels.
    const int w = 4100, h = 4000;
    _Static_assert((int64_t)4100 * 4000 > MAX_BUFFER_PIXELS, "over");
    _Static_assert((int64_t)4100 * 4000 * 4 < MAX_SHM_BYTES, "under");
    struct wl_shm_pool* pool = make_pool((int64_t)w * h * 4);
    struct wl_buffer* buffer =
        wl_shm_pool_create_buffer(pool, 0, w, h, w * 4, WL_SHM_FORMAT_ARGB8888);
    struct wl_surface* s = wl_compositor_create_surface(compositor);
    wl_surface_attach(s, buffer, 0, 0);
    wl_surface_commit(s);
  } else if (strcmp(mode, "big-pool") == 0) {
    make_pool((int64_t)MAX_SHM_BYTES + 4096);
  } else if (strcmp(mode, "destroyed-object") == 0) {
    struct wl_region* region = wl_compositor_create_region(compositor);
    uint32_t id = wl_proxy_get_id((struct wl_proxy*)region);
    wl_region_destroy(region);
    wl_display_roundtrip(display);  // the compositor has deleted it
    // wl_region.add(id, 0, 0, 10, 10): opcode 1, 24 bytes.
    uint32_t msg[6] = {id, (24u << 16) | 1u, 0, 0, 10, 10};
    raw_write(display, msg, sizeof(msg));
  } else if (strcmp(mode, "bad-version") == 0) {
    struct wl_registry* registry = wl_display_get_registry(display);
    wl_registry_add_listener(registry, &registry_listener, (void*)mode);
    wl_display_roundtrip(display);
    wl_registry_bind(registry, compositor_name, &wl_compositor_interface,
                     compositor_version + 10);
  } else if (strcmp(mode, "destroy-mid-commit") == 0) {
    struct wl_surface* s;
    struct xdg_surface* xs = make_toplevel(display, &s, "hostile");
    struct wl_shm_pool* pool = make_pool(64 * 64 * 4 * 2);
    struct wl_buffer* first =
        wl_shm_pool_create_buffer(pool, 0, 64, 64, 256, WL_SHM_FORMAT_ARGB8888);
    struct wl_buffer* second = wl_shm_pool_create_buffer(
        pool, 64 * 64 * 4, 64, 64, 256, WL_SHM_FORMAT_ARGB8888);
    // Legal but a classic crash: the pending buffer goes before the commit.
    wl_surface_attach(s, first, 0, 0);
    wl_buffer_destroy(first);
    wl_surface_commit(s);
    // Then the surface goes with a buffer attached and its role objects
    // still alive, and the client goes on using them.
    wl_surface_attach(s, second, 0, 0);
    wl_surface_destroy(s);
    xdg_surface_set_window_geometry(xs, 0, 0, 64, 64);
    xdg_surface_ack_configure(xs, last_configure);
  } else if (strcmp(mode, "flood") == 0) {
    struct wl_surface* s;
    make_toplevel(display, &s, "opencord-area-99");
    struct wl_shm_pool* pool = make_pool(64 * 64 * 4 * 2);
    struct wl_buffer* buffers[2] = {
        wl_shm_pool_create_buffer(pool, 0, 64, 64, 256, WL_SHM_FORMAT_ARGB8888),
        wl_shm_pool_create_buffer(pool, 64 * 64 * 4, 64, 64, 256,
                                  WL_SHM_FORMAT_ARGB8888)};
    for (int i = 0; i < 300; i++) {
      wl_surface_attach(s, buffers[i % 2], 0, 0);
      wl_surface_commit(s);
      wl_display_flush(display);
    }
    printf("FLOODED\n");
    fflush(stdout);
  } else if (strcmp(mode, "stale") == 0) {
    struct wl_surface* s;
    make_toplevel(display, &s, "opencord-area-98");
    struct wl_shm_pool* pool = make_pool(64 * 64 * 4 * 3);
    struct wl_buffer* b[3];
    for (int i = 0; i < 3; i++)
      b[i] = wl_shm_pool_create_buffer(pool, i * 64 * 64 * 4, 64, 64, 256,
                                       WL_SHM_FORMAT_ARGB8888);
    wl_surface_attach(s, b[0], 0, 0);  // A
    wl_surface_commit(s);
    wl_display_roundtrip(display);
    wl_callback_add_listener(wl_surface_frame(s), &frame_listener, NULL);
    wl_surface_attach(s, b[1], 0, 0);  // B, while A isn't presented
    wl_surface_commit(s);
    while (!callback_done && wl_display_dispatch(display) >= 0) {
    }
    wl_surface_attach(s, b[2], 0, 0);  // C
    wl_surface_commit(s);
    wl_display_roundtrip(display);
    printf("COMMITTED\n");
    fflush(stdout);
  } else if (strcmp(mode, "close-mid-request") == 0) {
    // wl_display.get_registry claims 24 bytes; only 12 arrive.
    uint32_t msg[3] = {1, (24u << 16) | 1u, 99};
    raw_write(display, msg, sizeof(msg));
    _exit(0);  // closes the socket mid-request
  } else if (strcmp(mode, "garbage") == 0) {
    uint32_t msg[2] = {1, (8u << 16) | 77u};  // wl_display has no opcode 77
    raw_write(display, msg, sizeof(msg));
  } else if (strcmp(mode, "object-flood") == 0) {
    for (int i = 0; i < 6000; i++) {
      wl_compositor_create_region(compositor);
      if (i % 500 == 0)
        wl_display_flush(display);
    }
  } else {
    fprintf(stderr, "hostile: unknown mode %s\n", mode);
    exit(64);
  }
}

int main(int argc, char** argv) {
  if (argc != 2) {
    fprintf(stderr, "usage: %s MODE\n", argv[0]);
    return 64;
  }
  const char* mode = argv[1];
  alarm(20);
  struct wl_display* display = wl_display_connect(NULL);
  if (!display) {
    fprintf(stderr, "hostile: no connection\n");
    return 64;
  }
  if (strcmp(mode, "bad-version") != 0) {
    struct wl_registry* registry = wl_display_get_registry(display);
    wl_registry_add_listener(registry, &registry_listener, (void*)mode);
    wl_display_roundtrip(display);
    if (!compositor || !shm || !wm) {
      fprintf(stderr, "hostile: globals missing\n");
      return 64;
    }
  }
  misbehave(display, mode);
  while (wl_display_roundtrip(display) >= 0)
    usleep(10000);
  fprintf(stderr, "hostile %s: disconnected (error %d)\n", mode,
          wl_display_get_error(display));
  return 0;
}
