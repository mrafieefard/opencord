// A Wayland seat's keymap and key repeat (host_wayland_keyboard.h).

#include "host_wayland_keyboard.h"

#include <string.h>
#include <sys/mman.h>
#include <unistd.h>

#include <algorithm>

namespace oc {
namespace {

// A keymap bigger than this is not taken (the page compositor's own cap).
constexpr size_t kMaxKeymap = 1 << 20;

}  // namespace

const wl_registry_listener HostWaylandKeyboard::kRegistry = {Global,
                                                             GlobalRemove};
const wl_seat_listener HostWaylandKeyboard::kSeat = {Capabilities, Name};
const wl_keyboard_listener HostWaylandKeyboard::kKeyboard = {
    Keymap, Enter, Leave, Key, Modifiers, Repeat};

std::unique_ptr<HostWaylandKeyboard> HostWaylandKeyboard::Create(
    wl_display* display) {
  if (display == nullptr) return nullptr;
  std::unique_ptr<HostWaylandKeyboard> keyboard(
      new HostWaylandKeyboard(display));
  if (!keyboard->Start()) return nullptr;
  return keyboard;
}

HostWaylandKeyboard::~HostWaylandKeyboard() {
  if (keyboard_ != nullptr) {
    if (wl_keyboard_get_version(keyboard_) >= WL_KEYBOARD_RELEASE_SINCE_VERSION)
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

bool HostWaylandKeyboard::Start() {
  queue_ = wl_display_create_queue(display_);
  wrapper_ = static_cast<wl_display*>(wl_proxy_create_wrapper(display_));
  if (queue_ == nullptr || wrapper_ == nullptr) return false;
  wl_proxy_set_queue(reinterpret_cast<wl_proxy*>(wrapper_), queue_);
  registry_ = wl_display_get_registry(wrapper_);
  if (registry_ == nullptr) return false;
  wl_registry_add_listener(registry_, &kRegistry, this);
  // The seat, then its keyboard's keymap and repeat. These block on the
  // compositor, never on the connection's own events.
  if (wl_display_roundtrip_queue(display_, queue_) < 0) return false;
  if (seat_ == nullptr) return false;
  if (wl_display_roundtrip_queue(display_, queue_) < 0) return false;
  if (keyboard_ == nullptr) return false;
  // From now on the connection's dispatcher runs their events as they
  // come (the header says why); what came meanwhile is taken in here.
  for (void* proxy : {static_cast<void*>(registry_), static_cast<void*>(seat_),
                      static_cast<void*>(keyboard_)})
    wl_proxy_set_queue(static_cast<wl_proxy*>(proxy), nullptr);
  wl_display_dispatch_queue_pending(display_, queue_);
  return true;
}

int HostWaylandKeyboard::Stranded() {
  return wl_display_dispatch_queue_pending(display_, queue_);
}

void HostWaylandKeyboard::Global(void* data, wl_registry* registry,
                                 uint32_t name, const char* interface,
                                 uint32_t version) {
  auto* self = static_cast<HostWaylandKeyboard*>(data);
  if (self->seat_ != nullptr || strcmp(interface, "wl_seat") != 0) return;
  // Version 5 has repeat_info and release.
  self->seat_ = static_cast<wl_seat*>(wl_registry_bind(
      registry, name, &wl_seat_interface, std::min<uint32_t>(version, 5)));
  wl_seat_add_listener(self->seat_, &kSeat, self);
}

void HostWaylandKeyboard::Capabilities(void* data, wl_seat* seat,
                                       uint32_t caps) {
  auto* self = static_cast<HostWaylandKeyboard*>(data);
  if (self->keyboard_ != nullptr || !(caps & WL_SEAT_CAPABILITY_KEYBOARD))
    return;
  self->keyboard_ = wl_seat_get_keyboard(seat);
  wl_keyboard_add_listener(self->keyboard_, &kKeyboard, self);
}

void HostWaylandKeyboard::Keymap(void* data, wl_keyboard*, uint32_t format,
                                 int32_t fd, uint32_t size) {
  auto* self = static_cast<HostWaylandKeyboard*>(data);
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

void HostWaylandKeyboard::Repeat(void* data, wl_keyboard*, int32_t rate,
                                 int32_t delay) {
  auto* self = static_cast<HostWaylandKeyboard*>(data);
  self->rate_ = rate;
  self->delay_ = delay;
}

}  // namespace oc
