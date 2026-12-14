// The host's keyboard as the app's own display has it, for the pages
// drawn inside Flutter (texture_page.h): its keymap and its key repeat,
// which the page compositor gives its pages so they type what the app
// would.
//
// On Wayland it is a wl_keyboard of GDK's own connection, on an event
// queue of its own (GTK 3 has no call that gives its keymap); on X11 the
// server's rules names (_XKB_RULES_NAMES, what setxkbmap sets) and its
// auto-repeat. Elsewhere nothing is known, and the compositor keeps its
// US keymap and its default repeat.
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

  // Takes in what changed since the last call. It reads only what has come
  // already (Wayland) or asks the server (X11); it never runs the GLib main
  // loop.
  virtual void Refresh() = 0;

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
