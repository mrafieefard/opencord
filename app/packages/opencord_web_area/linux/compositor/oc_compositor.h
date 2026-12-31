// A small Wayland compositor for plugin pages (Linux, experimental).
//
// It runs inside the app and serves helper processes that draw web content,
// so every request from a client is treated as hostile: validated, capped,
// and answered with a disconnect of that client, never a crash of the app.
//
// One private connection per helper (`add_client`, a socketpair; there is no
// socket file). Each page is a toplevel of a helper, tied to a web area by
// its app_id `opencord-area-<n>`. A toplevel binds to an area only if the
// host sized it (`set_size`) and expects that client there (`expect_area`),
// and no other page holds it. The order of set_app_id, set_size and
// expect_area doesn't matter, but both host calls must have come by the
// toplevel's first buffer: a toplevel still unbound then is sent `close`
// and never reported.
//
// Frames: the embedder calls view_presented(area, view) for every frame it
// was given, shown or dropped. Until it does, nothing newer of that view is
// copied or read back (the newest buffer is held); a view never presented
// stays frozen. Frame callbacks go to the client either way (after a
// present, or 100 ms). Each committed buffer becomes at most one frame.
//
// GPU buffers (Options::gpu): zwp_linux_dmabuf_v1 v4 is offered with the
// render node as its main device. A dmabuf frame is given to the embedder to
// import (Options::embedder_imports), or read back on a worker thread and
// given as pixels, on this main context, like a shared-memory frame.
//
// Focus: call dismiss_popups(area) before moving keyboard focus away from
// that area.
//
// Every rectangle reported is in the area's logical pixels; the embedder
// clips every view to [0,w]×[0,h] of its area. A popup's reported geometry
// is always inside the area, but its buffer (shadows, or a client that
// ignores the size it was given) may not be.
//
// No GTK or Flutter types. Everything runs on the GLib main context that was
// the thread's default when `create` was called; call it only from there.
// Callbacks may call back into the compositor, but must not destroy it.
// That includes dismiss_popups, key and keyboard_focus from view_added and
// view_removed (texture_page.cc moves the keyboard there): the view being
// removed is already off the stack and no longer has the keyboard, and a
// popup already done is not done again.
// Callbacks must not iterate the GLib main context (no nested main loop, no
// synchronous call that pumps it): a flush runs from a high-priority idle
// source, so iterating could destroy the client whose request libwayland is
// still handling.
#pragma once

#include <stdint.h>

#include <memory>
#include <string>
#include <vector>

namespace oc {

struct Limits {
  int max_surfaces = 16;                   // live wl_surfaces per client
  int max_popups = 8;                      // live xdg_popups per client
  // width * height of one buffer: up to the first whatever its page's size,
  // up to the second for a client with a page the app made that large
  // (set_size; BufferPixelLimit). The second is what one pool of
  // max_shm_bytes holds: more could never come as shared memory.
  int64_t max_buffer_pixels = 16'000'000;
  int64_t max_asked_buffer_pixels = (128 << 20) / 4;
  int max_buffer_side = 16384;             // width or height of one buffer
  int64_t max_shm_bytes = 128 << 20;       // one wl_shm pool
  // Shared-memory files a client keeps open in the app: one per pool, held
  // while the pool or any of its buffers lives.
  int max_pools = 32;
  int max_buffers = 256;      // live wl_buffers per client
  int max_input_objects = 4;  // per client: wl_pointers, wl_keyboards and
                              // wl_data_devices, each
  // Pixel copies are paced: past these, the newest buffer is held and copied
  // when the second is over (nothing is dropped, no client is cut off).
  int max_copies_per_second = 240;  // of one surface (a view or a cursor)
  int max_maps_per_second = 10;     // one surface mapped again after unmap
  // All of one client's surfaces, so new surfaces don't start over.
  int max_client_copies_per_second = 960;
  int max_client_maps_per_second = 20;
  // Per client. A copy costs the bytes it reads; rows far apart in the
  // client's memory cost at least 4 KiB each (one read a row).
  // A dmabuf read-back costs its pixels' bytes (width*height*4).
  int64_t max_copy_bytes_per_second = int64_t{1} << 30;
  // The same, for every client together.
  int64_t max_total_copy_bytes_per_second = int64_t{2} << 30;
  // dmabuf files a client keeps open in the app: one per plane of each of
  // its GPU buffers, and of each zwp_linux_buffer_params not used yet.
  int max_dmabuf_fds = 128;
  // GPU resets in a row during a client's read-backs, not caused by its
  // buffer as far as the driver says, before the client is dropped (one
  // the driver blames on its buffer drops it at once). A read-back that
  // works starts the count again.
  int max_gpu_resets_in_a_row = 3;
  int max_clients = 16;
};

struct Options {
  // GPU buffers: with `gpu` and a `render_node` (/dev/dri/renderD*, see
  // render_node_of_egl_display in oc_gpu.h) that has EGL on GBM,
  // zwp_linux_dmabuf_v1 v4 is offered, its main device that node. Otherwise
  // it isn't, and every frame is shared memory.
  bool gpu = false;
  std::string render_node;
  // The embedder imports dmabufs made on `render_node` into its own GL
  // context: dmabuf frames come with Frame::dmabuf and no pixels. Otherwise
  // (its context isn't EGL on that node) they are read back to pixels.
  bool embedder_imports = false;
  Limits limits;
};

// A dmabuf frame's planes.
struct Dmabuf {
  int width = 0, height = 0;
  uint32_t format = 0;  // DRM fourcc
  uint64_t modifier = 0;
  int n_planes = 0;
  int fds[4] = {-1, -1, -1, -1};  // owned, closed on destruction
  uint32_t offsets[4] = {0, 0, 0, 0};
  uint32_t strides[4] = {0, 0, 0, 0};
  Dmabuf() = default;
  Dmabuf(const Dmabuf&) = delete;
  Dmabuf& operator=(const Dmabuf&) = delete;
  ~Dmabuf();
};

// One frame of one view. Pixels are RGBA8 (premultiplied), top row first,
// `width * 4` bytes a row, when `has_pixels` (shared memory, or a dmabuf
// read back). Otherwise `dmabuf` is set, for the embedder to import: it may
// use it until it presents the view's next frame or the view is removed
// (the client's buffer is released then).
struct Frame {
  int64_t area = 0;
  uint32_t view = 0;
  std::string kind;           // what the client sent: "shm" or "dmabuf"
  int width = 0, height = 0;  // buffer pixels
  int scale = 1;
  bool has_pixels = false;
  std::vector<uint8_t> pixels;
  std::shared_ptr<Dmabuf> dmabuf;
  int64_t committed_at = 0;  // g_get_monotonic_time()
};

// A rectangle in the area's logical pixels; (0,0) is the area's top left.
struct ViewRect {
  int x = 0, y = 0, width = 0, height = 0;
};

struct Callbacks {
  void* data = nullptr;
  // A toplevel or popup of `area` got its first buffer (again, after a
  // view_removed, when it is mapped again).
  void (*view_added)(void* data,
                     int64_t area,
                     uint32_t view,
                     bool popup) = nullptr;
  // Where the view's buffer is drawn (`buffer`, shadows included; it may
  // leave the area) and its window geometry (`geometry`: for a popup, the
  // rectangle it was given, always inside the area).
  void (*view_moved)(void* data,
                     int64_t area,
                     uint32_t view,
                     ViewRect buffer,
                     ViewRect geometry) = nullptr;
  void (*view_removed)(void* data, int64_t area, uint32_t view) = nullptr;
  // New content. The embedder must call view_presented() once it has shown
  // or dropped it: nothing newer of the view is copied until then.
  void (*frame)(void* data, std::shared_ptr<Frame> frame) = nullptr;
  // The cursor over `area`: an RGBA image, or hidden (width 0).
  void (*cursor)(void* data,
                 int64_t area,
                 const uint8_t* rgba,
                 int width,
                 int height,
                 int hot_x,
                 int hot_y,
                 int scale) = nullptr;
  // The focused page copied text (capped in size).
  void (*selection_text)(void* data, const char* text) = nullptr;
  // A text field in `area` was focused (enabled, caret rectangle in the
  // area's logical pixels) or unfocused.
  void (*text_input)(void* data,
                     int64_t area,
                     bool enabled,
                     int x,
                     int y,
                     int width,
                     int height) = nullptr;
  // A client disconnected or was disconnected (a limit, a protocol error).
  // Not called for remove_client() or when the compositor is destroyed.
  void (*client_gone)(void* data, int client_id) = nullptr;
};

class Compositor {
 public:
  // Null if libwayland-server can't start.
  static std::unique_ptr<Compositor> create(const Options& options,
                                            const Callbacks& callbacks);
  ~Compositor();
  Compositor(const Compositor&) = delete;
  Compositor& operator=(const Compositor&) = delete;

  // A new client: returns the helper's end of a socketpair (the caller owns
  // it and hands it over as WAYLAND_SOCKET), or -1 (over max_clients, or the
  // socketpair failed). `*client_id` names it in remove_client/client_gone.
  int add_client(int* client_id);
  // `client_id` may show a page in `area`. Call it, and set_size(area), by
  // the page's first buffer (before or after its app_id); pages in areas not
  // expected for their client, or never sized, are refused.
  void expect_area(int client_id, int64_t area);
  // Disconnects it, on idle (it is safe inside a callback); its views are
  // then reported removed. It no longer counts against max_clients.
  void remove_client(int client_id);

  // Whether zwp_linux_dmabuf_v1 is offered; if not, `*why` says why.
  bool gpu_buffers(std::string* why) const;

  // The embedder can't import dmabufs after all (Options::embedder_imports
  // was set, and an import failed): from now on they are read back to
  // pixels. A frame already given stays the embedder's to present. One way
  // only; does nothing without embedder imports.
  void stop_embedder_imports();

  // Configures that area's toplevel fullscreen at w×h (logical) and keeps
  // its popups inside [0,w]×[0,h].
  void set_size(int64_t area, int w, int h, int scale);

  // Input, in the area's logical pixels.
  void pointer_motion(int64_t area, double x, double y);
  void pointer_leave(int64_t area);
  void pointer_axis(int64_t area, double dx, double dy);
  // Two fingers on a touchpad: how far the page goes, positive down/right.
  // No notches, and small moves add up. The stop says they lifted.
  void pointer_finger_axis(int64_t area, double dx, double dy);
  void pointer_finger_stop(int64_t area);
  // evdev_button: BTN_LEFT (0x110), BTN_RIGHT, BTN_MIDDLE...
  void pointer_button(int64_t area, uint32_t evdev_button, bool pressed);
  void keyboard_focus(int64_t area, bool focused);
  // evdev key code (X11 keycode - 8), to the focused area.
  void key(uint32_t evdev, bool pressed);
  // An xkb keymap in text form (XKB_KEYMAP_FORMAT_TEXT_V1); null or invalid
  // keeps the current one (US at start).
  void set_keymap(const char* xkb_text);
  // The host's key repeat, told to every page: `rate` repeats a second
  // after `delay` ms (rate 0: no repeat). The page's own toolkit repeats a
  // held key, so the host must not forward its own repeated presses.
  // Until it is called: 25 a second after 600 ms.
  void set_repeat_info(int32_t rate, int32_t delay);
  // The host's locked modifiers (Caps Lock, Num Lock) and active layout
  // (an index into the keymap's layouts), so a page typing in the focused
  // area types what the host would.
  void set_locks(bool caps_lock, bool num_lock, uint32_t layout);
  // Host clipboard text offered to the focused page (null = empty).
  void set_host_selection(const char* text_or_null);

  // The embedder showed or dropped the latest frame of the view. Required
  // for every frame: until it comes, nothing newer of the view is copied.
  void view_presented(int64_t area, uint32_t view);
  // Closes every popup of the area (the host clicked outside it). Call it
  // before moving keyboard focus away from that area: a popup holding a
  // grab is closed with an Escape, which it then gets with no keys held
  // and no clipboard offer if the area isn't focused.
  void dismiss_popups(int64_t area);

  struct Impl;

 private:
  Compositor();
  std::unique_ptr<Impl> impl_;
};

}  // namespace oc
