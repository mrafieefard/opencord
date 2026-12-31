// Plugin pages drawn inside Flutter (Linux compositor pages plan, Task 4):
// each page runs in a helper process, a toplevel of the app's own Wayland
// compositor, and its frames become an FlTextureGL that Dart draws as a
// `WebAreaTexture`; its popups (a <select> list, the context menu) become
// textures of their own, drawn over it.
//
// This is the interface of a module the plugin loads with dlopen
// (libopencord_web_area_pages.so, beside the plugin), never links: the
// compositor needs libwayland-server, libgbm and libdrm, which a system may
// lack, and the app must still start there (its pages are then floating,
// and the settings row says why). Plugin and module are built together, so
// C++ types cross between them.
//
// Everything runs on the GLib main context the module was made on, except
// FlTextureGL's populate, which Flutter calls on its raster thread.
#pragma once

#include <flutter_linux/flutter_linux.h>
#include <stdint.h>

#include <string>
#include <vector>

#include "oc_web_abi.h"

namespace oc {

// A popup over a page: its texture, where its buffer is drawn in the page's
// logical pixels (it may reach past the page; Dart clips it).
struct PagePopup {
  int64_t texture_id = 0;
  int x = 0, y = 0, width = 0, height = 0;
};

// The plugin's side. None of these may free the TexturePages.
struct TexturePagesHost {
  void* data = nullptr;
  // The helper made the page of `area`: `create` can be answered.
  void (*created)(void* data, int64_t area) = nullptr;
  // The page of `area` won't be made, or is gone with its helper (then
  // process_gone follows, unless the page is destroyed in here): why, the
  // signal that ended the helper (0: none), and whether the page had drawn
  // (its toplevel's first frame had come).
  void (*failed)(void* data, int64_t area, const char* why, int signal,
                 bool drew) = nullptr;
  // The web process of `area`'s page ended (process_gone follows): why, as
  // in web_process_end.h.
  void (*web_process_ended)(void* data, int64_t area, int reason) = nullptr;
  // No helper runs on `storage_dir` any more (see dir_busy).
  void (*released)(void* data, const char* storage_dir) = nullptr;
  // The popups over the page of `area` changed: all of them, bottom first.
  void (*popups)(void* data,
                 int64_t area,
                 const std::vector<PagePopup>& popups) = nullptr;
  // The page of `area` has the keyboard again (after focus, or once it is
  // shown again): its view is to take the focus in its helper's window,
  // which a hidden page gives up.
  void (*keyboard)(void* data, int64_t area) = nullptr;
  // A line for the app's log.
  void (*log)(void* data, const char* line) = nullptr;
};

class TexturePages {
 public:
  virtual ~TexturePages() = default;

  // The pages' OcWebApi table (the remote engine's); null after quit().
  // Its events reach the `events` given to create, as in-app pages' do.
  virtual const OcWebApi* api() = 0;

  // The texture of a page api()->create made: its id, for Dart. Call it
  // once per page, right after create.
  virtual int64_t add_page(int64_t area) = 0;

  // The page is laid out at width×height logical pixels, shown or not, and
  // takes input or not (a page covered by the app takes none). Call it
  // before each api()->set_frame (the helper shows the page at its first
  // set_frame, and the compositor must know its size by then).
  virtual void place(int64_t area, double width, double height, bool visible,
                     bool interactive) = 0;

  // The page has Flutter's focus: it gets the keys typed in the app's
  // window from now on, while it is shown, takes input and has drawn, and
  // until blur (or another page's focus). Never while it isn't: a page
  // hidden or covered meanwhile gets no key, and gets them again once it
  // shows. See texture_page_input.h.
  virtual void focus(int64_t area) = 0;

  // The page is to give up the keyboard: its popups close first (see
  // oc_compositor.h, "Focus"), then the keys it holds are released to it.
  virtual void blur(int64_t area) = 0;

  // A pointer event from Dart, in the page's logical pixels: `phase` is
  // hover, down, move, up, cancel, scroll, pan, panEnd or leave; `buttons`
  // Flutter's button bits; dx, dy a scroll's or pan's delta in logical
  // pixels.
  virtual void pointer(int64_t area,
                       const std::string& phase,
                       double x,
                       double y,
                       int64_t buttons,
                       double dx,
                       double dy) = 0;

  // The page's last frame shown, as BGRA rows (premultiplied, `width * 4`
  // a row); false when there is none in memory (a GPU buffer).
  virtual bool snapshot(int64_t area,
                        std::vector<uint8_t>* bgra,
                        int* width,
                        int* height) = 0;

  // After api()->destroy: the page's textures go.
  virtual void remove_page(int64_t area) = 0;

  // Whether a helper runs on the directory, or an old one isn't reaped
  // yet: no in-app view may be made on it until then.
  virtual bool dir_busy(const std::string& storage_dir) = 0;

  // How frames reach the textures, for the log: "GPU frames" or
  // "read-back frames: <why>".
  virtual std::string frames_line() = 0;

  // The app is closing: every helper is stopped (SIGTERM) and waited for,
  // up to 2 s, then killed. Destroy every page first. api() is null after.
  virtual void quit() = 0;
};

// The module's one export: makes the compositor (raising the process's
// soft limit of open files to its hard limit) and the remote engine. Null,
// with `*error` (g_free it), when the compositor can't start.
using TexturePagesNew = TexturePages* (*)(FlView* view,
                                          FlTextureRegistrar* registrar,
                                          const char* helper_path,
                                          const char* library_path,
                                          const TexturePagesHost* host,
                                          char** error);
constexpr const char* kTexturePagesNew = "oc_texture_pages_new";

}  // namespace oc
