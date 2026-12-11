// A small Wayland compositor for plugin pages (Linux, experimental).
//
// It runs inside the app and serves helper processes that draw web content,
// so every request from a client is treated as hostile: validated, capped,
// and answered with a disconnect of that client, never a crash of the app.
//
// One private connection per helper (`add_client`, a socketpair; there is no
// socket file). Each page is a toplevel of a helper, tied to a web area by
// its app_id `opencord-area-<n>`. A toplevel without a valid, free area is
// sent `close` and never reported.
//
// No GTK or Flutter types. Everything runs on the GLib main context that was
// the thread's default when `create` was called; call it only from there.
// Callbacks may call back into the compositor, but must not destroy it.
#pragma once

#include <stdint.h>

#include <memory>
#include <string>
#include <vector>

namespace oc {

struct Limits {
  int max_surfaces = 16;                   // live wl_surfaces per client
  int max_popups = 8;                      // live xdg_popups per client
  int64_t max_buffer_pixels = 16'000'000;  // width * height of one buffer
  int64_t max_shm_bytes = 128 << 20;       // one wl_shm pool
  int max_clients = 16;
};

struct Options {
  // GPU buffers (zwp_linux_dmabuf_v1) come with the GPU task; until then
  // every frame is shared memory and these are kept for it.
  bool gpu = false;
  std::string render_node;
  Limits limits;
};

// A dmabuf frame's planes (filled by the GPU path; empty until then).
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
// `width * 4` bytes a row, when `has_pixels`.
struct Frame {
  int64_t area = 0;
  uint32_t view = 0;
  std::string kind;           // "shm" or "dmabuf"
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
  // A toplevel or popup of `area` got its first buffer.
  void (*view_added)(void* data,
                     int64_t area,
                     uint32_t view,
                     bool popup) = nullptr;
  // Where the view's buffer is drawn (`buffer`, shadows included) and its
  // window geometry inside it (`geometry`, what popups are placed by).
  void (*view_moved)(void* data,
                     int64_t area,
                     uint32_t view,
                     ViewRect buffer,
                     ViewRect geometry) = nullptr;
  void (*view_removed)(void* data, int64_t area, uint32_t view) = nullptr;
  // New content. The embedder calls view_presented() once it has shown (or
  // dropped) it, so the client gets its frame callback.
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
  // Disconnects it, on idle (it is safe inside a callback); its views are
  // then reported removed. It no longer counts against max_clients.
  void remove_client(int client_id);

  // Configures that area's toplevel fullscreen at w×h (logical) and keeps
  // its popups inside [0,w]×[0,h].
  void set_size(int64_t area, int w, int h, int scale);

  // Input, in the area's logical pixels.
  void pointer_motion(int64_t area, double x, double y);
  void pointer_leave(int64_t area);
  // evdev_button: BTN_LEFT (0x110), BTN_RIGHT, BTN_MIDDLE...
  void pointer_axis(int64_t area, double dx, double dy);
  void pointer_button(int64_t area, uint32_t evdev_button, bool pressed);
  void keyboard_focus(int64_t area, bool focused);
  // evdev key code (X11 keycode - 8), to the focused area.
  void key(uint32_t evdev, bool pressed);
  // An xkb keymap in text form (XKB_KEYMAP_FORMAT_TEXT_V1); null or invalid
  // keeps the current one (US at start).
  void set_keymap(const char* xkb_text);
  // Host clipboard text offered to the focused page (null = empty).
  void set_host_selection(const char* text_or_null);

  void view_presented(int64_t area, uint32_t view);
  // Closes every popup of the area (the host clicked outside it).
  void dismiss_popups(int64_t area);

  struct Impl;

 private:
  Compositor();
  std::unique_ptr<Impl> impl_;
};

}  // namespace oc
