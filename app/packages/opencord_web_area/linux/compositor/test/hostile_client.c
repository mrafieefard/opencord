// A client that misbehaves on purpose, one way per run, on plain
// libwayland-client. The compositor must disconnect it, refuse it or pace
// it, and go on.
//
// usage: oc_compositor_hostile_client MODE [AREA]   (WAYLAND_SOCKET set)
//
// Disconnected (each breaks a rule or a limit):
//   surfaces popups big-buffer big-side big-pool pools pool-fds buffers
//   pointers keyboards data-devices destroyed-object bad-version
//   destroy-mid-commit close-mid-request garbage object-flood
// Legal but costly or sly (AREA is the page's area):
//   flood         area 99: 300 commits without waiting
//   stale         area 98: commits A, then B with a frame callback, waits
//                 for it, then commits C (buffers filled 40, 80, 120)
//   claim         a page in AREA; prints CLOSED or SHOWN
//   grab-exit     a page in AREA with a grab popup on the lower surface id,
//                 its data device made last; exits with them all alive
//   grab-wait     the same, then waits (for remove_client)
//   big-stride    300 commits of a 64x64 buffer with a 2 MiB stride
//   callback-flood 15 commits, each waiting for its frame callback
//   remap         60 times: unmap (null attach), map again
//   cursor-flood  on pointer enter, 300 cursor commits (2 MiB stride)
//   clipboard     pastes into a pipe, then into a file, then (after the
//                 keyboard leaves) from the old offer
//   grab-dismiss  a grab popup that ignores Escape; reports what it got
//   popup-reuse   a grab popup, dismissed, made again on the same surface
//   resurface     60 times: a new wl_surface and toplevel in AREA, shown,
//                 then destroyed
//   retoplevel    60 times: a new toplevel on the same wl_surface, shown,
//                 then destroyed
//   tall-stride   300 commits of a 1x16384 buffer, 4096 bytes a row
//   claim-wait    a toplevel in AREA that waits (2 s at most) for a sized
//                 configure before its first buffer; prints CLOSED or SHOWN
//   axis, axis-old  a page that says each scroll event it is sent, as the
//                 protocol has them; axis-old binds the seat at version 4,
//                 before frames and sources
//   drag, drag-old  a page that starts drags: one without a source, the
//                 same source three times, and the source of its selection
//                 (which it then destroys); says how each was answered.
//                 drag-old binds the data device manager at version 2
//   pointer       a 200x200 page with a 50x50 popup (no grab) at 75,75;
//                 says each enter, leave, move and button with the surface
//                 it is on. Destroys the popup when it is dismissed, and
//                 unmaps the page when the right button is pressed on it
//   draw:WxH      a page in AREA whose first buffer is WxH, whatever size it
//                 was given (prints DRAWN); when it is given a narrower one,
//                 it draws one more WxH buffer, late (prints LATE)
//   wild-popup    a popup that ignores the size it was given, then keeps
//                 drawing after its parent unmaps
//
// Exit 0 once the compositor has dropped the connection, killed by SIGALRM
// if it never does (20 s), 64 on bad usage. Requests the library can't express
// (a request on a destroyed object, a cut message, garbage) are written to the
// socket as raw wire bytes, after flushing what libwayland has queued.
#define _GNU_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <linux/input-event-codes.h>
#include <poll.h>
#include <stdarg.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <unistd.h>
#include <wayland-client.h>

#include "xdg-shell-client-protocol.h"

// Limits in oc_compositor.h (the defaults).
#define MAX_SHM_BYTES (128 << 20)
#define MAX_BUFFER_PIXELS 16000000
#define MAX_BUFFER_SIDE 16384
#define MAX_POOLS 32
#define MAX_BUFFERS 256
#define MAX_INPUT_OBJECTS 4
#define BIG_STRIDE (2 << 20)

static struct wl_compositor* compositor;
static struct wl_shm* shm;
static struct xdg_wm_base* wm;
static struct wl_seat* seat;
static struct wl_data_device_manager* ddm;
static uint32_t compositor_name, compositor_version;

static void say(const char* fmt, ...) __attribute__((format(printf, 1, 2)));
static void say(const char* fmt, ...) {
  va_list args;
  va_start(args, fmt);
  vprintf(fmt, args);
  va_end(args);
  printf("\n");
  fflush(stdout);
}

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
  } else if (strcmp(interface, "wl_seat") == 0) {
    seat = wl_registry_bind(registry, name, &wl_seat_interface,
                            strcmp(mode, "axis-old") == 0 ? 4 : 5);
  } else if (strcmp(interface, "wl_data_device_manager") == 0) {
    ddm = wl_registry_bind(registry, name, &wl_data_device_manager_interface,
                           strcmp(mode, "drag-old") == 0 ? 2 : 3);
  }
}
static void global_remove(void* data, struct wl_registry* r, uint32_t name) {}
static const struct wl_registry_listener registry_listener = {global,
                                                              global_remove};

// ---------------------------------------------------------------------------
// Listeners: what the compositor told us.

static uint32_t last_configure;
static void xs_configure(void* data, struct xdg_surface* s, uint32_t serial) {
  last_configure = serial;
}
static const struct xdg_surface_listener xs_listener = {xs_configure};

static int closed;
static int configured_w;  // the latest toplevel configure's width
static void tl_configure(void* d,
                         struct xdg_toplevel* t,
                         int32_t w,
                         int32_t h,
                         struct wl_array* states) {
  configured_w = w;
}
static void tl_close(void* d, struct xdg_toplevel* t) {
  closed = 1;
}
static const struct xdg_toplevel_listener tl_listener = {
    .configure = tl_configure,
    .close = tl_close};

static int popup_done;
static void popup_configure(void* d,
                            struct xdg_popup* p,
                            int32_t x,
                            int32_t y,
                            int32_t w,
                            int32_t h) {}
static void popup_done_event(void* d, struct xdg_popup* p) {
  popup_done++;
}
static void popup_repositioned(void* d, struct xdg_popup* p, uint32_t t) {}
static const struct xdg_popup_listener popup_listener = {
    .configure = popup_configure,
    .popup_done = popup_done_event,
    .repositioned = popup_repositioned};

static int callback_done;
static void frame_done(void* data, struct wl_callback* cb, uint32_t time) {
  callback_done = 1;
  wl_callback_destroy(cb);
}
static const struct wl_callback_listener frame_listener = {frame_done};

static int enters, enter_keys, left, held_mods;
static void kb_keymap(void* d,
                      struct wl_keyboard* k,
                      uint32_t format,
                      int32_t fd,
                      uint32_t size) {
  close(fd);
}
static void kb_enter(void* d,
                     struct wl_keyboard* k,
                     uint32_t serial,
                     struct wl_surface* s,
                     struct wl_array* keys) {
  enters++;
  enter_keys += (int)(keys->size / sizeof(uint32_t));
}
static void kb_leave(void* d,
                     struct wl_keyboard* k,
                     uint32_t serial,
                     struct wl_surface* s) {
  left = 1;
}
static int keys_seen;  // key events on this client's own keyboard
static void kb_key(void* d,
                   struct wl_keyboard* k,
                   uint32_t serial,
                   uint32_t time,
                   uint32_t key,
                   uint32_t state) {
  keys_seen++;
}
static int report_keyboard;  // "keyboard-state": say what the keyboard is
static void kb_modifiers(void* d,
                         struct wl_keyboard* k,
                         uint32_t serial,
                         uint32_t a,
                         uint32_t b,
                         uint32_t c,
                         uint32_t group) {
  if (a)
    held_mods++;  // modifiers sent while one is held
  if (report_keyboard) say("LOCKED %u LAYOUT %u", c, group);
}
static void kb_repeat(void* d, struct wl_keyboard* k, int32_t r, int32_t de) {
  if (report_keyboard) say("REPEAT %d %d", r, de);
}
static const struct wl_keyboard_listener kb_listener = {
    .keymap = kb_keymap,
    .enter = kb_enter,
    .leave = kb_leave,
    .key = kb_key,
    .modifiers = kb_modifiers,
    .repeat_info = kb_repeat};

static uint32_t pointer_serial;
static int pointer_entered;
static int report_axis;  // say each scroll event, and each enter
// "pointer": what the pointer is on, and what it does there.
static int report_pointer;
static struct wl_surface* page_surface;
static struct wl_surface* pointer_surface;
static int right_pressed;
static const char* pointer_on(void) {
  if (!pointer_surface) return "nothing";
  return pointer_surface == page_surface ? "page" : "popup";
}
static void ptr_enter(void* d,
                      struct wl_pointer* p,
                      uint32_t serial,
                      struct wl_surface* s,
                      wl_fixed_t x,
                      wl_fixed_t y) {
  pointer_serial = serial;
  pointer_entered = 1;
  if (report_axis) say("ENTERED");
  pointer_surface = s;
  if (report_pointer) say("ENTER %s", pointer_on());
}
static void ptr_leave(void* d,
                      struct wl_pointer* p,
                      uint32_t serial,
                      struct wl_surface* s) {
  if (report_pointer) say("LEAVE %s", pointer_on());
  pointer_surface = NULL;
}
static void ptr_motion(void* d,
                       struct wl_pointer* p,
                       uint32_t t,
                       wl_fixed_t x,
                       wl_fixed_t y) {
  if (report_pointer)
    say("MOVE %s %d,%d", pointer_on(), wl_fixed_to_int(x), wl_fixed_to_int(y));
}
static void ptr_button(void* d,
                       struct wl_pointer* p,
                       uint32_t serial,
                       uint32_t t,
                       uint32_t b,
                       uint32_t st) {
  if (report_pointer)
    say("%s %s %s", st ? "PRESS" : "RELEASE",
        b == BTN_LEFT ? "left" : b == BTN_RIGHT ? "right" : "other",
        pointer_on());
  if (st && b == BTN_RIGHT && pointer_surface == page_surface)
    right_pressed = 1;
}
static void ptr_axis(void* d,
                     struct wl_pointer* p,
                     uint32_t t,
                     uint32_t a,
                     wl_fixed_t v) {
  if (report_axis) say("AXIS %u %d", a, (int)v);
}
static void ptr_frame(void* d, struct wl_pointer* p) {
  if (report_axis) say("FRAME");
}
static void ptr_axis_source(void* d, struct wl_pointer* p, uint32_t s) {
  if (report_axis) say("SOURCE %u", s);
}
static void ptr_axis_stop(void* d,
                          struct wl_pointer* p,
                          uint32_t t,
                          uint32_t a) {
  if (report_axis) say("STOP %u", a);
}
static void ptr_axis_discrete(void* d,
                              struct wl_pointer* p,
                              uint32_t a,
                              int32_t v) {
  if (report_axis) say("DISCRETE %u %d", a, v);
}
static const struct wl_pointer_listener ptr_listener = {
    .enter = ptr_enter,
    .leave = ptr_leave,
    .motion = ptr_motion,
    .button = ptr_button,
    .axis = ptr_axis,
    .frame = ptr_frame,
    .axis_source = ptr_axis_source,
    .axis_stop = ptr_axis_stop,
    .axis_discrete = ptr_axis_discrete};

static struct wl_data_offer* current_offer;
static int offers;  // selections with an offer
static void dd_data_offer(void* d,
                          struct wl_data_device* dev,
                          struct wl_data_offer* offer) {}
static void dd_enter(void* d,
                     struct wl_data_device* dev,
                     uint32_t serial,
                     struct wl_surface* s,
                     wl_fixed_t x,
                     wl_fixed_t y,
                     struct wl_data_offer* offer) {}
static void dd_leave(void* d, struct wl_data_device* dev) {}
static void dd_motion(void* d,
                      struct wl_data_device* dev,
                      uint32_t t,
                      wl_fixed_t x,
                      wl_fixed_t y) {}
static void dd_drop(void* d, struct wl_data_device* dev) {}
static void dd_selection(void* d,
                         struct wl_data_device* dev,
                         struct wl_data_offer* offer) {
  if (offer) {
    current_offer = offer;
    offers++;
  }
}
static const struct wl_data_device_listener dd_listener = {
    .data_offer = dd_data_offer,
    .enter = dd_enter,
    .leave = dd_leave,
    .motion = dd_motion,
    .drop = dd_drop,
    .selection = dd_selection};

// ---------------------------------------------------------------------------
// Helpers

static void raw_write(struct wl_display* display,
                      const void* bytes,
                      size_t size) {
  wl_display_flush(display);
  if (write(wl_display_get_fd(display), bytes, size) != (ssize_t)size)
    fprintf(stderr, "hostile: raw write: %s\n", strerror(errno));
}

// Dispatches until *flag is set or the connection is gone (false).
static int wait_for(struct wl_display* display, int* flag) {
  while (!*flag)
    if (wl_display_dispatch(display) < 0)
      return 0;
  return 1;
}

static int memfd(int64_t size) {
  int fd = memfd_create("hostile", MFD_CLOEXEC);
  if (fd < 0 || ftruncate(fd, size) != 0) {
    perror("hostile: memfd");
    exit(64);
  }
  return fd;
}

static struct wl_shm_pool* make_pool(int64_t size) {
  int fd = memfd(size);
  struct wl_shm_pool* pool = wl_shm_create_pool(shm, fd, (int32_t)size);
  close(fd);
  return pool;
}

// A w×h buffer in its own pool, every byte `fill`.
static struct wl_buffer* make_buffer(int w, int h, int fill) {
  int64_t size = (int64_t)w * h * 4;
  int fd = memfd(size);
  void* p = mmap(NULL, size, PROT_WRITE, MAP_SHARED, fd, 0);
  if (p != MAP_FAILED) {
    memset(p, fill, size);
    munmap(p, size);
  }
  struct wl_shm_pool* pool = wl_shm_create_pool(shm, fd, (int32_t)size);
  close(fd);
  struct wl_buffer* b =
      wl_shm_pool_create_buffer(pool, 0, w, h, w * 4, WL_SHM_FORMAT_ARGB8888);
  wl_shm_pool_destroy(pool);
  return b;
}

// Two w×h buffers `BIG_STRIDE` bytes a row, in one pool near the size cap:
// few pixels, many bytes in between.
static void make_strided(int w,
                         int h,
                         struct wl_buffer** a,
                         struct wl_buffer** b) {
  int64_t size = (int64_t)BIG_STRIDE * h;
  struct wl_shm_pool* pool = make_pool(size);
  *a = wl_shm_pool_create_buffer(pool, 0, w, h, BIG_STRIDE,
                                 WL_SHM_FORMAT_ARGB8888);
  *b = wl_shm_pool_create_buffer(pool, w * 4, w, h, BIG_STRIDE,
                                 WL_SHM_FORMAT_ARGB8888);
  wl_shm_pool_destroy(pool);
}

static struct xdg_surface* make_toplevel(struct wl_display* display,
                                         struct wl_surface** surface,
                                         const char* app_id) {
  *surface = wl_compositor_create_surface(compositor);
  struct xdg_surface* xs = xdg_wm_base_get_xdg_surface(wm, *surface);
  xdg_surface_add_listener(xs, &xs_listener, NULL);
  struct xdg_toplevel* top = xdg_surface_get_toplevel(xs);
  xdg_toplevel_add_listener(top, &tl_listener, NULL);
  xdg_toplevel_set_app_id(top, app_id);
  wl_surface_commit(*surface);
  wl_display_roundtrip(display);
  xdg_surface_ack_configure(xs, last_configure);
  return xs;
}

// A page in `area`, shown with a w×h buffer.
static struct xdg_surface* make_page(struct wl_display* display,
                                     struct wl_surface** surface,
                                     const char* area,
                                     int w,
                                     int h) {
  char app_id[64];
  snprintf(app_id, sizeof(app_id), "opencord-area-%s", area);
  struct xdg_surface* xs = make_toplevel(display, surface, app_id);
  wl_surface_attach(*surface, make_buffer(w, h, 0x80), 0, 0);
  wl_surface_commit(*surface);
  wl_display_roundtrip(display);
  return xs;
}

// A popup of `parent` on `surface`, w×h at (x,y), shown with a w×h buffer.
static struct xdg_popup* make_popup(struct wl_display* display,
                                    struct wl_surface* surface,
                                    struct xdg_surface* parent,
                                    int x,
                                    int y,
                                    int w,
                                    int h,
                                    int grab,
                                    struct xdg_surface** xs_out) {
  struct xdg_positioner* pos = xdg_wm_base_create_positioner(wm);
  xdg_positioner_set_size(pos, w, h);
  xdg_positioner_set_anchor_rect(pos, x, y, 1, 1);
  struct xdg_surface* xs = xdg_wm_base_get_xdg_surface(wm, surface);
  xdg_surface_add_listener(xs, &xs_listener, NULL);
  struct xdg_popup* popup = xdg_surface_get_popup(xs, parent, pos);
  xdg_popup_add_listener(popup, &popup_listener, NULL);
  xdg_positioner_destroy(pos);
  if (grab)
    xdg_popup_grab(popup, seat, 0);
  wl_surface_commit(surface);
  wl_display_roundtrip(display);
  xdg_surface_ack_configure(xs, last_configure);
  wl_surface_attach(surface, make_buffer(w, h, 0x40), 0, 0);
  wl_surface_commit(surface);
  wl_display_roundtrip(display);
  if (xs_out)
    *xs_out = xs;
  return popup;
}

static struct wl_keyboard* get_keyboard(void) {
  struct wl_keyboard* k = wl_seat_get_keyboard(seat);
  wl_keyboard_add_listener(k, &kb_listener, NULL);
  return k;
}

static struct wl_data_device* get_data_device(void) {
  struct wl_data_device* d = wl_data_device_manager_get_data_device(ddm, seat);
  wl_data_device_add_listener(d, &dd_listener, NULL);
  return d;
}

// Asks `offer` for text into `fd` (closed here).
static void receive(struct wl_display* display,
                    struct wl_data_offer* offer,
                    int fd) {
  wl_data_offer_receive(offer, "text/plain;charset=utf-8", fd);
  close(fd);
  wl_display_flush(display);
}

// Reads `fd` until end of file or `ms` without data; returns the text.
static int read_all(int fd, char* out, int cap, int ms) {
  int got = 0;
  for (;;) {
    struct pollfd p = {fd, POLLIN, 0};
    if (poll(&p, 1, ms) <= 0)
      break;
    ssize_t n = read(fd, out + got, cap - 1 - got);
    if (n <= 0)
      break;
    got += n;
  }
  out[got] = 0;
  return got;
}

// ---------------------------------------------------------------------------
// Modes that break a rule: the compositor disconnects the client.

static int break_rule(struct wl_display* display, const char* mode) {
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
  } else if (strcmp(mode, "big-side") == 0) {
    // Few pixels, but wider than max_buffer_side.
    const int w = MAX_BUFFER_SIDE + 1;
    struct wl_shm_pool* pool = make_pool((int64_t)w * 4);
    wl_shm_pool_create_buffer(pool, 0, w, 1, w * 4, WL_SHM_FORMAT_ARGB8888);
  } else if (strcmp(mode, "big-pool") == 0) {
    make_pool((int64_t)MAX_SHM_BYTES + 4096);
  } else if (strcmp(mode, "pools") == 0) {
    for (int i = 0; i < MAX_POOLS + 8; i++)
      make_pool(4096);
  } else if (strcmp(mode, "pool-fds") == 0) {
    // Each buffer keeps its pool's file open after the pool is destroyed.
    for (int i = 0; i < MAX_POOLS + 8; i++) {
      struct wl_shm_pool* pool = make_pool(4096);
      wl_shm_pool_create_buffer(pool, 0, 16, 16, 64, WL_SHM_FORMAT_ARGB8888);
      wl_shm_pool_destroy(pool);
    }
  } else if (strcmp(mode, "buffers") == 0) {
    struct wl_shm_pool* pool = make_pool(4096);
    for (int i = 0; i < MAX_BUFFERS + 44; i++)
      wl_shm_pool_create_buffer(pool, 0, 16, 16, 64, WL_SHM_FORMAT_ARGB8888);
  } else if (strcmp(mode, "pointers") == 0) {
    for (int i = 0; i < MAX_INPUT_OBJECTS + 2; i++)
      wl_seat_get_pointer(seat);
  } else if (strcmp(mode, "keyboards") == 0) {
    for (int i = 0; i < MAX_INPUT_OBJECTS + 2; i++)
      wl_seat_get_keyboard(seat);
  } else if (strcmp(mode, "data-devices") == 0) {
    for (int i = 0; i < MAX_INPUT_OBJECTS + 2; i++)
      wl_data_device_manager_get_data_device(ddm, seat);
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
    return 0;
  }
  return 1;
}

// ---------------------------------------------------------------------------
// Legal modes: the compositor must pace or refuse them, and go on.

static void flood(struct wl_display* display, const char* area) {
  struct wl_surface* s;
  char app_id[64];
  snprintf(app_id, sizeof(app_id), "opencord-area-%s", area);
  make_toplevel(display, &s, app_id);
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
  say("FLOODED");
}

static void stale(struct wl_display* display) {
  struct wl_surface* s;
  make_toplevel(display, &s, "opencord-area-98");
  struct wl_buffer* b[3];
  for (int i = 0; i < 3; i++)
    b[i] = make_buffer(64, 64, 40 * (i + 1));
  wl_surface_attach(s, b[0], 0, 0);  // A
  wl_surface_commit(s);
  wl_display_roundtrip(display);
  wl_callback_add_listener(wl_surface_frame(s), &frame_listener, NULL);
  wl_surface_attach(s, b[1], 0, 0);  // B, while A isn't presented
  wl_surface_commit(s);
  wait_for(display, &callback_done);
  wl_surface_attach(s, b[2], 0, 0);  // C
  wl_surface_commit(s);
  wl_display_roundtrip(display);
  say("COMMITTED");
}

// A page with a grab popup on the lower surface id and the data device made
// last, so that when the client goes its popup is destroyed first while its
// page (with the keyboard) and its data device are still there.
static void grab_and_go(struct wl_display* display,
                        const char* area,
                        int wait) {
  struct wl_surface* popup_surface = wl_compositor_create_surface(compositor);
  struct wl_surface* s;
  struct xdg_surface* page = make_page(display, &s, area, 200, 200);
  make_popup(display, popup_surface, page, 0, 0, 50, 50, 1, NULL);
  get_data_device();  // made last
  wl_display_roundtrip(display);
  if (!wait) {
    say("CLOSING");
    _exit(0);
  }
  say("READY");
}

static void claim(struct wl_display* display, const char* area) {
  struct wl_surface* s;
  make_page(display, &s, area, 64, 64);
  wl_display_roundtrip(display);
  say(closed ? "CLOSED" : "SHOWN");
}

static void big_stride(struct wl_display* display, const char* area) {
  struct wl_surface* s;
  char app_id[64];
  snprintf(app_id, sizeof(app_id), "opencord-area-%s", area);
  make_toplevel(display, &s, app_id);
  struct wl_buffer *a, *b;
  make_strided(64, 64, &a, &b);
  for (int i = 0; i < 300; i++) {
    wl_surface_attach(s, i % 2 ? b : a, 0, 0);
    wl_surface_commit(s);
    wl_display_flush(display);
  }
  say("FLOODED");
}

static void callback_flood(struct wl_display* display, const char* area) {
  struct wl_surface* s;
  make_page(display, &s, area, 64, 64);
  struct wl_buffer* buffers[2] = {make_buffer(64, 64, 1),
                                  make_buffer(64, 64, 2)};
  for (int i = 0; i < 15; i++) {
    callback_done = 0;
    wl_callback_add_listener(wl_surface_frame(s), &frame_listener, NULL);
    wl_surface_attach(s, buffers[i % 2], 0, 0);
    wl_surface_commit(s);
    if (!wait_for(display, &callback_done))
      return;
  }
  say("DONE");
}

static void remap(struct wl_display* display, const char* area) {
  struct wl_surface* s;
  struct xdg_surface* xs = make_page(display, &s, area, 64, 64);
  struct wl_buffer* buffer = make_buffer(64, 64, 3);
  for (int i = 0; i < 60; i++) {
    wl_surface_attach(s, NULL, 0, 0);  // unmapped
    wl_surface_commit(s);
    wl_surface_commit(s);  // starts over: a configure comes
    wl_display_roundtrip(display);
    xdg_surface_ack_configure(xs, last_configure);
    wl_surface_attach(s, buffer, 0, 0);  // mapped again
    wl_surface_commit(s);
    wl_display_flush(display);
  }
  wl_display_roundtrip(display);
  say("REMAPPED");
}

static void cursor_flood(struct wl_display* display, const char* area) {
  struct wl_pointer* pointer = wl_seat_get_pointer(seat);
  wl_pointer_add_listener(pointer, &ptr_listener, NULL);
  struct wl_surface* s;
  make_page(display, &s, area, 200, 200);
  say("MAPPED");
  if (!wait_for(display, &pointer_entered))
    return;
  struct wl_surface* cursor = wl_compositor_create_surface(compositor);
  wl_pointer_set_cursor(pointer, pointer_serial, cursor, 0, 0);
  struct wl_buffer *a, *b;
  make_strided(32, 32, &a, &b);
  for (int i = 0; i < 300; i++) {
    wl_surface_attach(cursor, i % 2 ? b : a, 0, 0);
    wl_surface_commit(cursor);
    wl_display_flush(display);
  }
  wl_display_roundtrip(display);
  say("FLOODED");
}

static void clipboard(struct wl_display* display, const char* area) {
  get_keyboard();
  get_data_device();
  struct wl_surface* s;
  make_page(display, &s, area, 64, 64);
  say("MAPPED");
  // The host focuses the area: the host clipboard is offered.
  while (!current_offer)
    if (wl_display_dispatch(display) < 0)
      return;
  struct wl_data_offer* offer = current_offer;
  char text[256];
  int fds[2];
  if (pipe2(fds, O_CLOEXEC) != 0)
    exit(64);
  receive(display, offer, fds[1]);
  read_all(fds[0], text, sizeof(text), 2000);
  close(fds[0]);
  say("PIPE %s", text);
  // A regular file: the compositor's write() could block on it.
  int file = memfd(0);
  receive(display, offer, dup(file));
  wl_display_roundtrip(display);
  usleep(300000);
  wl_display_roundtrip(display);
  struct stat st;
  fstat(file, &st);
  close(file);
  say("FILE %lld", (long long)st.st_size);
  // The host moves focus away; the old offer must not work any more.
  if (!wait_for(display, &left))
    return;
  if (pipe2(fds, O_CLOEXEC) != 0)
    exit(64);
  receive(display, offer, fds[1]);
  int n = read_all(fds[0], text, sizeof(text), 1000);
  close(fds[0]);
  say("STALE %d", n);
}

static void grab_dismiss(struct wl_display* display, const char* area) {
  get_keyboard();
  get_data_device();
  struct wl_surface* s;
  struct xdg_surface* page = make_page(display, &s, area, 200, 200);
  struct wl_surface* popup_surface = wl_compositor_create_surface(compositor);
  make_popup(display, popup_surface, page, 10, 10, 50, 50, 1, NULL);
  wl_display_roundtrip(display);
  enters = enter_keys = offers = held_mods = 0;
  say("READY");
  // Escape is ignored, as a hostile page would.
  while (!popup_done)
    if (wl_display_dispatch(display) < 0)
      return;
  wl_display_roundtrip(display);
  say("ENTERS %d KEYS %d OFFERS %d MODS %d", enters, enter_keys, offers,
      held_mods);
}

// Says the key repeat and the locked modifiers and layout it is told, and
// stays until the host is done.
static void keyboard_state(struct wl_display* display, const char* area) {
  report_keyboard = 1;
  get_keyboard();
  struct wl_surface* s;
  make_page(display, &s, area, 64, 64);
  wl_display_roundtrip(display);
  say("READY");
  while (wl_display_dispatch(display) >= 0) {
  }
}

// The app's host keyboard (host_wayland_keyboard.h) beside the page's
// own, as GDK's beside the app's: this loop dispatches only the default
// queue, as GDK's main loop does. After `keys` key events it says what the
// host keyboard left on its private queue and the repeat it has.
void* oc_test_host_keyboard_new(struct wl_display* display);
int oc_test_host_keyboard_stranded(void* keyboard);
int oc_test_host_keyboard_rate(void* keyboard);
int oc_test_host_keyboard_delay(void* keyboard);
int oc_test_host_keyboard_has_keymap(void* keyboard);
void oc_test_host_keyboard_free(void* keyboard);

static void host_keyboard(struct wl_display* display, const char* area) {
  const int keys = 40;
  get_keyboard();
  struct wl_surface* s;
  make_page(display, &s, area, 64, 64);
  void* host = oc_test_host_keyboard_new(display);
  if (!host) {
    say("NO HOST KEYBOARD");
    return;
  }
  say("READY");
  while (keys_seen < keys)
    if (wl_display_dispatch(display) < 0)
      return;
  wl_display_roundtrip(display);
  say("STRANDED %d", oc_test_host_keyboard_stranded(host));
  say("HOST REPEAT %d %d KEYMAP %d", oc_test_host_keyboard_rate(host),
      oc_test_host_keyboard_delay(host),
      oc_test_host_keyboard_has_keymap(host));
  oc_test_host_keyboard_free(host);
  while (wl_display_dispatch(display) >= 0) {
  }
}

// Says each scroll event, in the order they come, until the host is done.
static void axis(struct wl_display* display, const char* area) {
  report_axis = 1;
  wl_pointer_add_listener(wl_seat_get_pointer(seat), &ptr_listener, NULL);
  struct wl_surface* s;
  make_page(display, &s, area, 64, 64);
  say("READY");
  while (wl_display_dispatch(display) >= 0) {
  }
}

static int cancels, action;  // the source's; the newest action (-1: none)
static void pointer(struct wl_display* display, const char* area) {
  struct xdg_surface* popup_xs;
  struct wl_surface* popup_surface;
  struct xdg_surface* page = make_page(display, &page_surface, area, 200, 200);
  popup_surface = wl_compositor_create_surface(compositor);
  struct xdg_popup* popup = make_popup(display, popup_surface, page, 100, 100,
                                       50, 50, 0, &popup_xs);
  report_pointer = 1;
  wl_pointer_add_listener(wl_seat_get_pointer(seat), &ptr_listener, NULL);
  wl_display_roundtrip(display);
  say("READY");
  while (wl_display_dispatch(display) >= 0) {
    if (popup_done && popup) {
      if (pointer_surface == popup_surface) pointer_surface = NULL;
      xdg_popup_destroy(popup);
      popup = NULL;
      xdg_surface_destroy(popup_xs);
      wl_surface_destroy(popup_surface);
      wl_display_roundtrip(display);
      say("POPUP CLOSED");
    }
    if (right_pressed == 1) {
      right_pressed = 2;
      wl_surface_attach(page_surface, NULL, 0, 0);
      wl_surface_commit(page_surface);
      wl_display_roundtrip(display);
      say("UNMAPPED");
    }
  }
}

static void draw(struct wl_display* display,
                 const char* area,
                 int w,
                 int h) {
  struct wl_surface* s;
  make_page(display, &s, area, w, h);
  if (wl_display_roundtrip(display) < 0) return;
  say("DRAWN");
  int given = configured_w;
  while (wl_display_dispatch(display) >= 0) {
    if (configured_w < given) {
      wl_surface_attach(s, make_buffer(w, h, 0x90), 0, 0);
      wl_surface_commit(s);
      if (wl_display_roundtrip(display) < 0) return;
      say("LATE");
    }
    given = configured_w;
  }
}

static void src_target(void* d, struct wl_data_source* s, const char* m) {}
static void src_send(void* d,
                     struct wl_data_source* s,
                     const char* m,
                     int32_t fd) {
  close(fd);
}
static void src_cancelled(void* d, struct wl_data_source* s) { cancels++; }
static void src_performed(void* d, struct wl_data_source* s) {}
static void src_finished(void* d, struct wl_data_source* s) {}
static void src_action(void* d, struct wl_data_source* s, uint32_t a) {
  action = (int)a;
}
static const struct wl_data_source_listener src_listener = {
    .target = src_target,
    .send = src_send,
    .cancelled = src_cancelled,
    .dnd_drop_performed = src_performed,
    .dnd_finished = src_finished,
    .action = src_action};

static struct wl_data_source* make_source(void) {
  struct wl_data_source* source =
      wl_data_device_manager_create_data_source(ddm);
  wl_data_source_add_listener(source, &src_listener, NULL);
  wl_data_source_offer(source, "text/plain;charset=utf-8");
  return source;
}

static void answered(struct wl_display* display, const char* what) {
  wl_display_roundtrip(display);
  say("%s CANCELLED %d ACTION %d", what, cancels, action);
  cancels = 0;
  action = -1;
}

static void drag(struct wl_display* display, const char* area) {
  action = -1;
  report_axis = 1;
  get_keyboard();
  struct wl_data_device* device = get_data_device();
  wl_pointer_add_listener(wl_seat_get_pointer(seat), &ptr_listener, NULL);
  struct wl_surface* s;
  make_page(display, &s, area, 64, 64);
  say("READY");
  // The host's pointer comes onto the page, and its keyboard with it.
  if (!wait_for(display, &pointer_entered) || !wait_for(display, &enters))
    return;
  wl_data_device_start_drag(device, NULL, s, NULL, pointer_serial);
  answered(display, "NULL");
  struct wl_data_source* source = make_source();
  for (int i = 0; i < 3; i++)
    wl_data_device_start_drag(device, source, s, NULL, pointer_serial);
  answered(display, "REPEATED");
  wl_data_source_destroy(source);
  source = make_source();
  wl_data_device_set_selection(device, source, pointer_serial);
  wl_data_device_start_drag(device, source, s, NULL, pointer_serial);
  answered(display, "SELECTION");
  wl_data_source_destroy(source);
  wl_display_roundtrip(display);
  say("DRAGGED");
  while (wl_display_dispatch(display) >= 0) {
  }
}

static void popup_reuse(struct wl_display* display, const char* area) {
  get_keyboard();
  struct wl_surface* s;
  struct xdg_surface* page = make_page(display, &s, area, 200, 200);
  struct wl_surface* popup_surface = wl_compositor_create_surface(compositor);
  for (int round = 1; round <= 2; round++) {
    popup_done = 0;
    struct xdg_surface* xs;
    struct xdg_popup* popup =
        make_popup(display, popup_surface, page, 10, 10, 50, 50, 1, &xs);
    say("OPEN %d", round);
    while (!popup_done)
      if (wl_display_dispatch(display) < 0)
        return;
    say("DONE %d", round);
    // Closed: the role goes, the wl_surface stays for the next one.
    wl_surface_attach(popup_surface, NULL, 0, 0);
    wl_surface_commit(popup_surface);
    xdg_popup_destroy(popup);
    xdg_surface_destroy(xs);
    wl_display_roundtrip(display);
  }
}

// A page made from nothing, shown with `buffer`, then destroyed: `fresh`
// makes a new wl_surface each time, else only a new role on `*surface`.
static void page_cycle(struct wl_display* display,
                       const char* area,
                       struct wl_buffer* buffer,
                       struct wl_surface** surface,
                       int fresh) {
  char app_id[64];
  snprintf(app_id, sizeof(app_id), "opencord-area-%s", area);
  if (fresh || !*surface)
    *surface = wl_compositor_create_surface(compositor);
  struct xdg_surface* xs = xdg_wm_base_get_xdg_surface(wm, *surface);
  xdg_surface_add_listener(xs, &xs_listener, NULL);
  struct xdg_toplevel* top = xdg_surface_get_toplevel(xs);
  xdg_toplevel_set_app_id(top, app_id);
  wl_surface_commit(*surface);
  wl_display_roundtrip(display);
  xdg_surface_ack_configure(xs, last_configure);
  wl_surface_attach(*surface, buffer, 0, 0);
  wl_surface_commit(*surface);
  wl_display_roundtrip(display);
  if (!fresh) {
    wl_surface_attach(*surface, NULL, 0, 0);
    wl_surface_commit(*surface);
  }
  xdg_toplevel_destroy(top);
  xdg_surface_destroy(xs);
  if (fresh)
    wl_surface_destroy(*surface);
  wl_display_roundtrip(display);
}

static void recreate(struct wl_display* display, const char* area, int fresh) {
  struct wl_buffer* buffer = make_buffer(1, 1, 5);
  struct wl_surface* surface = NULL;
  for (int i = 0; i < 60; i++)
    page_cycle(display, area, buffer, &surface, fresh);
  say("RECREATED");
}

static void tall_stride(struct wl_display* display, const char* area) {
  struct wl_surface* s;
  char app_id[64];
  snprintf(app_id, sizeof(app_id), "opencord-area-%s", area);
  make_toplevel(display, &s, app_id);
  const int h = MAX_BUFFER_SIDE, stride = 4096;
  struct wl_shm_pool* pool = make_pool((int64_t)stride * h);
  struct wl_buffer* b[2] = {
      wl_shm_pool_create_buffer(pool, 0, 1, h, stride, WL_SHM_FORMAT_ARGB8888),
      wl_shm_pool_create_buffer(pool, 4, 1, h, stride, WL_SHM_FORMAT_ARGB8888)};
  wl_shm_pool_destroy(pool);
  for (int i = 0; i < 300; i++) {
    wl_surface_attach(s, b[i % 2], 0, 0);
    wl_surface_commit(s);
    wl_display_flush(display);
  }
  wl_display_roundtrip(display);
  say("FLOODED");
}

static void claim_wait(struct wl_display* display, const char* area) {
  struct wl_surface* s;
  char app_id[64];
  snprintf(app_id, sizeof(app_id), "opencord-area-%s", area);
  struct xdg_surface* xs = make_toplevel(display, &s, app_id);
  say("WAITING");
  for (int i = 0; i < 200 && configured_w <= 0 && !closed; i++) {
    if (wl_display_roundtrip(display) < 0)
      return;
    usleep(10000);
  }
  xdg_surface_ack_configure(xs, last_configure);
  wl_surface_attach(s, make_buffer(64, 64, 0x80), 0, 0);
  wl_surface_commit(s);
  wl_display_roundtrip(display);
  wl_display_roundtrip(display);
  say(closed ? "CLOSED" : "SHOWN");
}

static void wild_popup(struct wl_display* display, const char* area) {
  struct wl_surface* s;
  struct xdg_surface* page = make_page(display, &s, area, 200, 150);
  struct wl_surface* ps = wl_compositor_create_surface(compositor);
  struct xdg_positioner* pos = xdg_wm_base_create_positioner(wm);
  xdg_positioner_set_size(pos, 50, 50);
  xdg_positioner_set_anchor_rect(pos, 10, 10, 1, 1);
  struct xdg_surface* xs = xdg_wm_base_get_xdg_surface(wm, ps);
  xdg_surface_add_listener(xs, &xs_listener, NULL);
  struct xdg_popup* popup = xdg_surface_get_popup(xs, page, pos);
  xdg_popup_add_listener(popup, &popup_listener, NULL);
  wl_surface_commit(ps);
  wl_display_roundtrip(display);
  xdg_surface_ack_configure(xs, last_configure);
  // Not the 50×50 it was given: a huge geometry far outside, a big buffer.
  xdg_surface_set_window_geometry(xs, -5000, -5000, 100000, 100000);
  wl_surface_attach(ps, make_buffer(1000, 1000, 0x20), 0, 0);
  wl_surface_commit(ps);
  wl_display_roundtrip(display);
  say("POPUP");
  // Its parent unmaps: popup_done. It goes on drawing.
  wl_surface_attach(s, NULL, 0, 0);
  wl_surface_commit(s);
  wl_display_roundtrip(display);
  struct wl_buffer* again = make_buffer(50, 50, 0x30);
  for (int i = 0; i < 5; i++) {
    wl_surface_attach(ps, again, 0, 0);
    wl_surface_commit(ps);
    wl_display_roundtrip(display);
  }
  say("AFTER %d", popup_done);
}

static int legal(struct wl_display* display,
                 const char* mode,
                 const char* area) {
  int w, h;
  if (strcmp(mode, "flood") == 0)
    flood(display, area ? area : "99");
  else if (strcmp(mode, "stale") == 0)
    stale(display);
  else if (!area)
    return 0;
  else if (strcmp(mode, "claim") == 0)
    claim(display, area);
  else if (strcmp(mode, "grab-exit") == 0)
    grab_and_go(display, area, 0);
  else if (strcmp(mode, "grab-wait") == 0)
    grab_and_go(display, area, 1);
  else if (strcmp(mode, "big-stride") == 0)
    big_stride(display, area);
  else if (strcmp(mode, "callback-flood") == 0)
    callback_flood(display, area);
  else if (strcmp(mode, "remap") == 0)
    remap(display, area);
  else if (strcmp(mode, "cursor-flood") == 0)
    cursor_flood(display, area);
  else if (strcmp(mode, "clipboard") == 0)
    clipboard(display, area);
  else if (strcmp(mode, "grab-dismiss") == 0)
    grab_dismiss(display, area);
  else if (strcmp(mode, "popup-reuse") == 0)
    popup_reuse(display, area);
  else if (strcmp(mode, "keyboard-state") == 0)
    keyboard_state(display, area);
  else if (strcmp(mode, "axis") == 0 || strcmp(mode, "axis-old") == 0)
    axis(display, area);
  else if (sscanf(mode, "draw:%dx%d", &w, &h) == 2)
    draw(display, area, w, h);
  else if (strcmp(mode, "pointer") == 0)
    pointer(display, area);
  else if (strcmp(mode, "drag") == 0 || strcmp(mode, "drag-old") == 0)
    drag(display, area);
  else if (strcmp(mode, "host-keyboard") == 0)
    host_keyboard(display, area);
  else if (strcmp(mode, "resurface") == 0)
    recreate(display, area, 1);
  else if (strcmp(mode, "retoplevel") == 0)
    recreate(display, area, 0);
  else if (strcmp(mode, "tall-stride") == 0)
    tall_stride(display, area);
  else if (strcmp(mode, "claim-wait") == 0)
    claim_wait(display, area);
  else if (strcmp(mode, "wild-popup") == 0)
    wild_popup(display, area);
  else
    return 0;
  return 1;
}

int main(int argc, char** argv) {
  if (argc != 2 && argc != 3) {
    fprintf(stderr, "usage: %s MODE [AREA]\n", argv[0]);
    return 64;
  }
  const char* mode = argv[1];
  const char* area = argc == 3 ? argv[2] : NULL;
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
    if (!compositor || !shm || !wm || !seat || !ddm) {
      fprintf(stderr, "hostile: globals missing\n");
      return 64;
    }
  }
  if (!break_rule(display, mode) && !legal(display, mode, area)) {
    fprintf(stderr, "hostile: unknown mode %s (or no AREA)\n", mode);
    return 64;
  }
  while (wl_display_roundtrip(display) >= 0)
    usleep(10000);
  fprintf(stderr, "hostile %s: disconnected (error %d)\n", mode,
          wl_display_get_error(display));
  return 0;
}
