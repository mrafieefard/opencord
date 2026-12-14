// The host's keymap and key repeat (texture_page_keymap.h).

#include "texture_page_keymap.h"

#include <sys/mman.h>
#include <unistd.h>
#include <xkbcommon/xkbcommon.h>

#include <algorithm>
#include <cstring>
#include <vector>

#if defined(OC_HOST_WAYLAND) && defined(GDK_WINDOWING_WAYLAND)
#include <gdk/gdkwayland.h>
#include <wayland-client.h>
#endif
#if defined(OC_HOST_X11) && defined(GDK_WINDOWING_X11)
#include <X11/XKBlib.h>
#include <X11/Xatom.h>
#include <X11/Xlib.h>
#include <gdk/gdkx.h>
#endif

namespace oc {
namespace {

// A keymap bigger than this is not taken (the compositor's own cap).
constexpr size_t kMaxKeymap = 1 << 20;

#if defined(OC_HOST_WAYLAND) && defined(GDK_WINDOWING_WAYLAND)

// A seat's keyboard on GDK's connection. Its proxies are on a queue of
// their own, so GDK never dispatches them; Refresh() does, with only the
// events GDK has already read.
class WaylandKeymap : public HostKeymap {
 public:
  explicit WaylandKeymap(wl_display* display) : display_(display) {}

  ~WaylandKeymap() override {
    if (keyboard_ != nullptr) {
      if (wl_keyboard_get_version(keyboard_) >=
          WL_KEYBOARD_RELEASE_SINCE_VERSION)
        wl_keyboard_release(keyboard_);
      else
        wl_keyboard_destroy(keyboard_);
    }
    if (seat_ != nullptr) {
      if (wl_seat_get_version(seat_) >= WL_SEAT_RELEASE_SINCE_VERSION)
        wl_seat_release(seat_);
      else
        wl_seat_destroy(seat_);
    }
    if (registry_ != nullptr) wl_registry_destroy(registry_);
    if (wrapper_ != nullptr) wl_proxy_wrapper_destroy(wrapper_);
    if (queue_ != nullptr) wl_event_queue_destroy(queue_);
  }

  bool Start() {
    queue_ = wl_display_create_queue(display_);
    wrapper_ = static_cast<wl_display*>(wl_proxy_create_wrapper(display_));
    if (queue_ == nullptr || wrapper_ == nullptr) return false;
    wl_proxy_set_queue(reinterpret_cast<wl_proxy*>(wrapper_), queue_);
    registry_ = wl_display_get_registry(wrapper_);
    if (registry_ == nullptr) return false;
    wl_registry_add_listener(registry_, &kRegistry, this);
    // The seat, then its keyboard's keymap and repeat. These block on the
    // compositor, not on the GLib main loop.
    if (wl_display_roundtrip_queue(display_, queue_) < 0) return false;
    if (seat_ == nullptr) return false;
    if (wl_display_roundtrip_queue(display_, queue_) < 0) return false;
    return keyboard_ != nullptr;
  }

  void Refresh() override {
    wl_display_dispatch_queue_pending(display_, queue_);
  }

 private:
  static void Global(void* data, wl_registry* registry, uint32_t name,
                     const char* interface, uint32_t version) {
    auto* self = static_cast<WaylandKeymap*>(data);
    if (self->seat_ != nullptr || strcmp(interface, "wl_seat") != 0) return;
    // Version 5 has repeat_info and release.
    self->seat_ = static_cast<wl_seat*>(wl_registry_bind(
        registry, name, &wl_seat_interface, std::min<uint32_t>(version, 5)));
    wl_seat_add_listener(self->seat_, &kSeat, self);
  }
  static void GlobalRemove(void*, wl_registry*, uint32_t) {}
  static constexpr wl_registry_listener kRegistry = {Global, GlobalRemove};

  static void Capabilities(void* data, wl_seat* seat, uint32_t caps) {
    auto* self = static_cast<WaylandKeymap*>(data);
    if (self->keyboard_ != nullptr || !(caps & WL_SEAT_CAPABILITY_KEYBOARD))
      return;
    self->keyboard_ = wl_seat_get_keyboard(seat);
    wl_keyboard_add_listener(self->keyboard_, &kKeyboard, self);
  }
  static void Name(void*, wl_seat*, const char*) {}
  static constexpr wl_seat_listener kSeat = {Capabilities, Name};

  static void Keymap(void* data, wl_keyboard*, uint32_t format, int32_t fd,
                     uint32_t size) {
    auto* self = static_cast<WaylandKeymap*>(data);
    if (format == WL_KEYBOARD_KEYMAP_FORMAT_XKB_V1 && size > 0 &&
        size <= kMaxKeymap) {
      void* map = mmap(nullptr, size, PROT_READ, MAP_PRIVATE, fd, 0);
      if (map != MAP_FAILED) {
        const char* text = static_cast<const char*>(map);
        self->keymap_.assign(text, strnlen(text, size));
        munmap(map, size);
      }
    }
    close(fd);
  }
  static void Enter(void*, wl_keyboard*, uint32_t, wl_surface*, wl_array*) {}
  static void Leave(void*, wl_keyboard*, uint32_t, wl_surface*) {}
  static void Key(void*, wl_keyboard*, uint32_t, uint32_t, uint32_t, uint32_t) {
  }
  static void Modifiers(void*, wl_keyboard*, uint32_t, uint32_t, uint32_t,
                        uint32_t, uint32_t) {}
  static void Repeat(void* data, wl_keyboard*, int32_t rate, int32_t delay) {
    auto* self = static_cast<WaylandKeymap*>(data);
    self->rate_ = rate;
    self->delay_ = delay;
  }
  static constexpr wl_keyboard_listener kKeyboard = {Keymap, Enter,     Leave,
                                                     Key,    Modifiers, Repeat};

  wl_display* display_;
  wl_event_queue* queue_ = nullptr;
  wl_display* wrapper_ = nullptr;
  wl_registry* registry_ = nullptr;
  wl_seat* seat_ = nullptr;
  wl_keyboard* keyboard_ = nullptr;
};

#endif

#if defined(OC_HOST_X11) && defined(GDK_WINDOWING_X11)

// The X server's: its rules names (rules, model, layout, variant, options)
// compiled by xkbcommon, and its auto-repeat.
class X11Keymap : public HostKeymap {
 public:
  explicit X11Keymap(Display* display)
      : display_(display), xkb_(xkb_context_new(XKB_CONTEXT_NO_FLAGS)) {}
  ~X11Keymap() override {
    if (xkb_ != nullptr) xkb_context_unref(xkb_);
  }

  void Refresh() override {
    ReadNames();
    unsigned int delay = 0, interval = 0;
    XKeyboardState state;
    XGetKeyboardControl(display_, &state);
    if (state.global_auto_repeat == AutoRepeatModeOff) {
      rate_ = 0;
      delay_ = 0;
    } else if (XkbGetAutoRepeatRate(display_, XkbUseCoreKbd, &delay,
                                    &interval) &&
               interval > 0) {
      rate_ = static_cast<int32_t>(std::max(1u, 1000 / interval));
      delay_ = static_cast<int32_t>(delay);
    }
  }

 private:
  void ReadNames() {
    if (xkb_ == nullptr) return;
    Atom names = XInternAtom(display_, "_XKB_RULES_NAMES", True);
    if (names == None) return;
    Atom type = None;
    int format = 0;
    unsigned long count = 0, after = 0;
    unsigned char* data = nullptr;
    if (XGetWindowProperty(display_, DefaultRootWindow(display_), names, 0,
                           1024, False, XA_STRING, &type, &format, &count,
                           &after, &data) != Success ||
        data == nullptr) {
      return;
    }
    // Five strings, each ended by a NUL: rules, model, layout, variant,
    // options.
    std::vector<std::string> parts;
    std::string part;
    for (unsigned long i = 0; i < count && format == 8; i++) {
      if (data[i] == 0) {
        parts.push_back(part);
        part.clear();
      } else {
        part += static_cast<char>(data[i]);
      }
    }
    XFree(data);
    parts.resize(5);
    if (parts == names_ && !keymap_.empty()) return;
    names_ = parts;
    xkb_rule_names rmlvo = {parts[0].c_str(), parts[1].c_str(),
                            parts[2].c_str(), parts[3].c_str(),
                            parts[4].c_str()};
    xkb_keymap* keymap =
        xkb_keymap_new_from_names(xkb_, &rmlvo, XKB_KEYMAP_COMPILE_NO_FLAGS);
    if (keymap == nullptr) return;
    char* text = xkb_keymap_get_as_string(keymap, XKB_KEYMAP_FORMAT_TEXT_V1);
    if (text != nullptr) keymap_ = text;
    free(text);
    xkb_keymap_unref(keymap);
  }

  Display* display_;
  xkb_context* xkb_;
  std::vector<std::string> names_;
};

#endif

}  // namespace

std::unique_ptr<HostKeymap> HostKeymap::create(GdkDisplay* display) {
  if (display == nullptr) return nullptr;
#if defined(OC_HOST_WAYLAND) && defined(GDK_WINDOWING_WAYLAND)
  if (GDK_IS_WAYLAND_DISPLAY(display)) {
    auto keymap = std::make_unique<WaylandKeymap>(
        gdk_wayland_display_get_wl_display(display));
    if (!keymap->Start()) return nullptr;
    keymap->Refresh();
    return keymap;
  }
#endif
#if defined(OC_HOST_X11) && defined(GDK_WINDOWING_X11)
  if (GDK_IS_X11_DISPLAY(display)) {
    auto keymap =
        std::make_unique<X11Keymap>(gdk_x11_display_get_xdisplay(display));
    keymap->Refresh();
    return keymap;
  }
#endif
  return nullptr;
}

}  // namespace oc
