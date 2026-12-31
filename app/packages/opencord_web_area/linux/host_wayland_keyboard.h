// The keymap and key repeat of a Wayland seat, read on a connection that
// someone else dispatches (GDK's, in the app; texture_page_keymap.h).
//
// It binds its own wl_seat and wl_keyboard. Their first events (the seat,
// the keymap, the repeat) are read on a private queue, so Create blocks only
// on the compositor and never dispatches the connection's own events. Then
// the proxies move to the connection's default queue: whoever dispatches it
// (GDK's main loop) runs their events as they come, so nothing piles up on
// a queue nobody reads. A keyboard gets every key, modifiers, enter and
// leave event its client's focus gets, and each enter holds a reference to
// a surface: a private queue drained only now and then would grow with
// every key typed in the app, for as long as it runs.
//
// No GTK here: the compositor's tests run it in their plain Wayland client.
#pragma once

#include <stdint.h>
#include <wayland-client.h>

#include <memory>
#include <string>

namespace oc {

class HostWaylandKeyboard {
 public:
  // Null when the connection has no seat with a keyboard.
  static std::unique_ptr<HostWaylandKeyboard> Create(wl_display* display);
  ~HostWaylandKeyboard();

  HostWaylandKeyboard(const HostWaylandKeyboard&) = delete;
  HostWaylandKeyboard& operator=(const HostWaylandKeyboard&) = delete;

  // The keymap in XKB's text form; empty until one is known.
  const std::string& keymap() const { return keymap_; }
  // Repeats a second (0: none) after `delay` ms; negative until known.
  int32_t rate() const { return rate_; }
  int32_t delay() const { return delay_; }

  // For tests: the events of this keyboard that came on the private queue
  // after Create, which nobody dispatches (0 when they all went to the
  // default queue). Dispatches them.
  int Stranded();

 private:
  explicit HostWaylandKeyboard(wl_display* display) : display_(display) {}
  bool Start();

  static void Global(void* data, wl_registry* registry, uint32_t name,
                     const char* interface, uint32_t version);
  static void GlobalRemove(void*, wl_registry*, uint32_t) {}
  static void Capabilities(void* data, wl_seat* seat, uint32_t caps);
  static void Name(void*, wl_seat*, const char*) {}
  static void Keymap(void* data, wl_keyboard*, uint32_t format, int32_t fd,
                     uint32_t size);
  static void Enter(void*, wl_keyboard*, uint32_t, wl_surface*, wl_array*) {}
  static void Leave(void*, wl_keyboard*, uint32_t, wl_surface*) {}
  static void Key(void*, wl_keyboard*, uint32_t, uint32_t, uint32_t, uint32_t) {
  }
  static void Modifiers(void*, wl_keyboard*, uint32_t, uint32_t, uint32_t,
                        uint32_t, uint32_t) {}
  static void Repeat(void* data, wl_keyboard*, int32_t rate, int32_t delay);

  static const wl_registry_listener kRegistry;
  static const wl_seat_listener kSeat;
  static const wl_keyboard_listener kKeyboard;

  wl_display* display_;
  wl_event_queue* queue_ = nullptr;
  wl_display* wrapper_ = nullptr;
  wl_registry* registry_ = nullptr;
  wl_seat* seat_ = nullptr;
  wl_keyboard* keyboard_ = nullptr;
  std::string keymap_;
  int32_t rate_ = -1;
  int32_t delay_ = -1;
};

}  // namespace oc
