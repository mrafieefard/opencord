// The host's keyboard as the app's own display has it, for the pages
// drawn inside Flutter (texture_page.h): its keymap and its key repeat,
// which the page compositor gives its pages so they type what the app
// would.
//
// On Wayland it is a wl_keyboard of GDK's own connection
// (host_wayland_keyboard.h; GTK 3 has no call that gives its keymap); on
// X11 the server's own keymap of its core keyboard (xkbcommon-x11; what
// setxkbmap, xkbcomp and xmodmap made it), read again when its rules names
// (_XKB_RULES_NAMES) change or GDK says the keys changed, and its
// auto-repeat. Built or run without xkbcommon-x11 (it is loaded on first
// use), the X11 keymap is rebuilt from the rules names only: a keymap
// loaded by other means isn't seen, and the page types with the layout the
// names give. Elsewhere nothing is known, and the compositor keeps its US
// keymap and its default repeat.
#pragma once

#include <gtk/gtk.h>
#include <stdint.h>

#include <memory>
#include <string>

namespace oc {

class HostKeymap {
 public:
  // Null when the display is neither, or its keyboard can't be read.
  static std::unique_ptr<HostKeymap> create(GdkDisplay* display);
  virtual ~HostKeymap() = default;

  // Takes in what changed since the last call: what GDK's main loop has
  // dispatched to the seat's keyboard (Wayland), or the server's answer
  // (X11). It never runs the GLib main loop.
  virtual void Refresh() = 0;

  // The next Refresh() reads the keymap again, though nothing it looks at
  // says it changed (GDK's keys-changed: xmodmap changes no rules name).
  virtual void Invalidate() {}

  // The keymap in XKB's text form; empty until one is known.
  const std::string& keymap() const { return keymap_; }
  // Repeats a second (0: none) after `delay` ms; negative until known.
  int32_t rate() const { return rate_; }
  int32_t delay() const { return delay_; }

 protected:
  std::string keymap_;
  int32_t rate_ = -1;
  int32_t delay_ = -1;
};

}  // namespace oc
