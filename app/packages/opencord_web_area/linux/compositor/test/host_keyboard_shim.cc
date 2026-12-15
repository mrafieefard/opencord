// The app's host keyboard (../../host_wayland_keyboard.h) for the hostile
// client, which is C.

#include "../../host_wayland_keyboard.h"

extern "C" {

void* oc_test_host_keyboard_new(struct wl_display* display) {
  return oc::HostWaylandKeyboard::Create(display).release();
}

int oc_test_host_keyboard_stranded(void* keyboard) {
  return static_cast<oc::HostWaylandKeyboard*>(keyboard)->Stranded();
}

int oc_test_host_keyboard_rate(void* keyboard) {
  return static_cast<oc::HostWaylandKeyboard*>(keyboard)->rate();
}

int oc_test_host_keyboard_delay(void* keyboard) {
  return static_cast<oc::HostWaylandKeyboard*>(keyboard)->delay();
}

int oc_test_host_keyboard_has_keymap(void* keyboard) {
  return !static_cast<oc::HostWaylandKeyboard*>(keyboard)->keymap().empty();
}

void oc_test_host_keyboard_free(void* keyboard) {
  delete static_cast<oc::HostWaylandKeyboard*>(keyboard);
}

}  // extern "C"
