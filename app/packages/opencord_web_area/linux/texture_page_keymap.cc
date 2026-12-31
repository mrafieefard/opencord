// The host's keymap and key repeat (texture_page_keymap.h).

#include "texture_page_keymap.h"

#include <xkbcommon/xkbcommon.h>

#include <algorithm>
#include <cstdlib>
#include <utility>
#include <vector>

#if defined(OC_HOST_WAYLAND) && defined(GDK_WINDOWING_WAYLAND)
#include <gdk/gdkwayland.h>

#include "host_wayland_keyboard.h"
#endif
#if defined(OC_HOST_X11) && defined(GDK_WINDOWING_X11)
#include <X11/XKBlib.h>
#include <X11/Xatom.h>
#include <X11/Xlib.h>
#include <gdk/gdkx.h>
#if defined(OC_HOST_XKB_X11)
#include <X11/Xlib-xcb.h>
#include <dlfcn.h>
#include <xkbcommon/xkbcommon-x11.h>
#endif
#endif

namespace oc {
namespace {

#if defined(OC_HOST_WAYLAND) && defined(GDK_WINDOWING_WAYLAND)

// A seat's keyboard on GDK's connection (host_wayland_keyboard.h): GDK's
// main loop runs its events, Refresh() takes in what they left.
class WaylandKeymap : public HostKeymap {
 public:
  explicit WaylandKeymap(std::unique_ptr<HostWaylandKeyboard> keyboard)
      : keyboard_(std::move(keyboard)) {}

  void Refresh() override {
    if (keyboard_->keymap() != keymap_) keymap_ = keyboard_->keymap();
    rate_ = keyboard_->rate();
    delay_ = keyboard_->delay();
  }

 private:
  std::unique_ptr<HostWaylandKeyboard> keyboard_;
};

#endif

#if defined(OC_HOST_X11) && defined(GDK_WINDOWING_X11)

#if defined(OC_HOST_XKB_X11)
// xkbcommon-x11 and X11-xcb, loaded on first use: the pages library is
// also loaded on Wayland, where neither need be installed. Null members
// when they can't be loaded.
struct XkbX11 {
  decltype(&XGetXCBConnection) connection = nullptr;
  decltype(&xkb_x11_setup_xkb_extension) setup = nullptr;
  decltype(&xkb_x11_get_core_keyboard_device_id) core_keyboard = nullptr;
  decltype(&xkb_x11_keymap_new_from_device) keymap = nullptr;

  static const XkbX11& Get() {
    static const XkbX11 loaded = [] {
      XkbX11 x;
      void* xcb = dlopen("libX11-xcb.so.1", RTLD_NOW | RTLD_LOCAL);
      void* xkb = dlopen("libxkbcommon-x11.so.0", RTLD_NOW | RTLD_LOCAL);
      if (xcb == nullptr || xkb == nullptr) return x;
      x.connection = reinterpret_cast<decltype(x.connection)>(
          dlsym(xcb, "XGetXCBConnection"));
      x.setup = reinterpret_cast<decltype(x.setup)>(
          dlsym(xkb, "xkb_x11_setup_xkb_extension"));
      x.core_keyboard = reinterpret_cast<decltype(x.core_keyboard)>(
          dlsym(xkb, "xkb_x11_get_core_keyboard_device_id"));
      x.keymap = reinterpret_cast<decltype(x.keymap)>(
          dlsym(xkb, "xkb_x11_keymap_new_from_device"));
      if (!x.connection || !x.setup || !x.core_keyboard || !x.keymap)
        return XkbX11();
      return x;
    }();
    return loaded;
  }
};
#endif

// The X server's: the keymap of its core keyboard, as the server has it
// (with xkbcommon-x11, loaded when there: what setxkbmap, xkbcomp and
// xmodmap made it), else
// its rules names (rules, model, layout, variant, options) compiled by
// xkbcommon; and its auto-repeat. Read again when the names change or GDK
// says the keys changed.
class X11Keymap : public HostKeymap {
 public:
  explicit X11Keymap(Display* display)
      : display_(display), xkb_(xkb_context_new(XKB_CONTEXT_NO_FLAGS)) {}
  ~X11Keymap() override {
    if (xkb_ != nullptr) xkb_context_unref(xkb_);
  }

  void Invalidate() override { names_.clear(); }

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
    xkb_keymap* keymap = FromServer();
    if (keymap == nullptr) {
      xkb_rule_names rmlvo = {parts[0].c_str(), parts[1].c_str(),
                              parts[2].c_str(), parts[3].c_str(),
                              parts[4].c_str()};
      keymap =
          xkb_keymap_new_from_names(xkb_, &rmlvo, XKB_KEYMAP_COMPILE_NO_FLAGS);
    }
    if (keymap == nullptr) return;
    char* text = xkb_keymap_get_as_string(keymap, XKB_KEYMAP_FORMAT_TEXT_V1);
    if (text != nullptr) keymap_ = text;
    free(text);
    xkb_keymap_unref(keymap);
  }

  // The core keyboard's keymap from the server; null without
  // xkbcommon-x11 or when the server won't give it.
  xkb_keymap* FromServer() {
#if defined(OC_HOST_XKB_X11)
    const XkbX11& x = XkbX11::Get();
    if (x.keymap == nullptr) return nullptr;
    xcb_connection_t* connection = x.connection(display_);
    if (connection == nullptr) return nullptr;
    if (!xkb_ready_) {
      xkb_ready_ = x.setup(connection, XKB_X11_MIN_MAJOR_XKB_VERSION,
                           XKB_X11_MIN_MINOR_XKB_VERSION,
                           XKB_X11_SETUP_XKB_EXTENSION_NO_FLAGS, nullptr,
                           nullptr, nullptr, nullptr) != 0;
      if (!xkb_ready_) return nullptr;
    }
    const int32_t device = x.core_keyboard(connection);
    if (device < 0) return nullptr;
    return x.keymap(xkb_, connection, device, XKB_KEYMAP_COMPILE_NO_FLAGS);
#else
    return nullptr;
#endif
  }

  Display* display_;
  xkb_context* xkb_;
  std::vector<std::string> names_;
#if defined(OC_HOST_XKB_X11)
  bool xkb_ready_ = false;  // xkbcommon-x11 has set up XKB on display_
#endif
};

#endif

}  // namespace

std::unique_ptr<HostKeymap> HostKeymap::create(GdkDisplay* display) {
  if (display == nullptr) return nullptr;
#if defined(OC_HOST_WAYLAND) && defined(GDK_WINDOWING_WAYLAND)
  if (GDK_IS_WAYLAND_DISPLAY(display)) {
    auto keyboard = HostWaylandKeyboard::Create(
        gdk_wayland_display_get_wl_display(display));
    if (!keyboard) return nullptr;
    auto keymap = std::make_unique<WaylandKeymap>(std::move(keyboard));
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
