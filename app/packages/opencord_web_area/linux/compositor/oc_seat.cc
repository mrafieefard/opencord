// The compositor's seat: pointer, keyboard, keymap, cursor, the clipboard
// (wl_data_device, selection only) and text-input-v3 (advertised; the
// embedder is told about focused fields).
//
// Input goes only to the client that owns the surface it is for: one page's
// helper never sees another's pointer, keys or clipboard.
#include <fcntl.h>
#include <glib-unix.h>
#include <linux/input-event-codes.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <unistd.h>

#include <algorithm>
#include <cerrno>
#include <cmath>
#include <cstring>

#include "oc_compositor_internal.h"
#include "text-input-unstable-v3-server-protocol.h"
#include "xdg-shell-server-protocol.h"

namespace oc {

// ---------------------------------------------------------------------------
// Clipboard pipes: never block the app's main loop, never outlive it.

struct Transfer {
  Impl* c = nullptr;
  int fd = -1;
  bool writing = false;  // to the page (it pastes), or from it (it copied)
  std::string data;      // to write, or read so far
  size_t done = 0;
  GSource* watch = nullptr;
  GSource* timeout = nullptr;
};

static void EndTransfer(Transfer* t) {
  Impl* c = t->c;
  c->transfers.erase(std::remove(c->transfers.begin(), c->transfers.end(), t),
                     c->transfers.end());
  for (GSource** source : {&t->watch, &t->timeout})
    if (*source) {
      g_source_destroy(*source);
      g_source_unref(*source);
    }
  if (t->fd >= 0)
    close(t->fd);
  delete t;
}

static gboolean TransferReady(gint fd, GIOCondition, gpointer data) {
  auto* t = static_cast<Transfer*>(data);
  if (t->writing) {
    while (t->done < t->data.size()) {
      ssize_t n = write(fd, t->data.data() + t->done, t->data.size() - t->done);
      if (n < 0 && errno == EINTR)
        continue;
      if (n < 0 && errno == EAGAIN)
        return G_SOURCE_CONTINUE;
      if (n <= 0)
        break;
      t->done += n;
    }
    EndTransfer(t);
    return G_SOURCE_REMOVE;
  }
  char buf[16384];
  ssize_t n = read(fd, buf, sizeof(buf));
  if (n < 0 && (errno == EINTR || errno == EAGAIN))
    return G_SOURCE_CONTINUE;
  if (n > 0) {
    if (t->data.size() + n > kMaxSelectionBytes) {
      OC_LOG("a page copied more than %zu bytes: dropped", kMaxSelectionBytes);
      EndTransfer(t);
      return G_SOURCE_REMOVE;
    }
    t->data.append(buf, n);
    return G_SOURCE_CONTINUE;
  }
  Impl* c = t->c;
  std::string text = std::move(t->data);
  EndTransfer(t);
  if (g_utf8_validate(text.data(), text.size(), nullptr) && Callable(c) &&
      c->cb.selection_text)
    c->cb.selection_text(c->cb.data, text.c_str());
  return G_SOURCE_REMOVE;
}

static gboolean TransferTimeout(gpointer data) {
  auto* t = static_cast<Transfer*>(data);
  OC_LOG("a clipboard transfer took too long: dropped");
  g_source_unref(t->timeout);
  t->timeout = nullptr;
  EndTransfer(t);
  return G_SOURCE_REMOVE;
}

// Takes `fd`, closing it in every case.
static void StartTransfer(Impl* c, int fd, bool writing, std::string data) {
  if ((int)c->transfers.size() >= kMaxTransfers) {
    close(fd);
    return;
  }
  int flags = fcntl(fd, F_GETFL);
  if (flags < 0 || fcntl(fd, F_SETFL, flags | O_NONBLOCK) < 0) {
    close(fd);
    return;
  }
  auto* t = new Transfer();
  t->c = c;
  t->fd = fd;
  t->writing = writing;
  t->data = std::move(data);
  t->watch = g_unix_fd_source_new(
      fd, writing ? (GIOCondition)(G_IO_OUT | G_IO_ERR | G_IO_HUP)
                  : (GIOCondition)(G_IO_IN | G_IO_ERR | G_IO_HUP));
  g_source_set_callback(t->watch, (GSourceFunc)(void*)TransferReady, t,
                        nullptr);
  g_source_attach(t->watch, c->context);
  t->timeout = g_timeout_source_new_seconds(5);
  g_source_set_callback(t->timeout, TransferTimeout, t, nullptr);
  g_source_attach(t->timeout, c->context);
  c->transfers.push_back(t);
}

// ---------------------------------------------------------------------------
// Focus

static void SendModifiers(Impl* c, Surface* s) {
  uint32_t serial = wl_display_next_serial(c->display);
  for (wl_resource* k : s->owner->keyboards)
    wl_keyboard_send_modifiers(
        k, serial,
        xkb_state_serialize_mods(c->xkb_state_, XKB_STATE_MODS_DEPRESSED),
        xkb_state_serialize_mods(c->xkb_state_, XKB_STATE_MODS_LATCHED),
        xkb_state_serialize_mods(c->xkb_state_, XKB_STATE_MODS_LOCKED),
        xkb_state_serialize_layout(c->xkb_state_, XKB_STATE_LAYOUT_EFFECTIVE));
}

static void SendSelectionOffer(Impl* c, ClientState* cs);

static bool TextFieldOpen(ClientState* cs);

// `full`: the page gets the keys held now and the host clipboard. Not full
// (a popup in an unfocused area closed with an Escape): neither.
static void SetKeyboardFocus(Impl* c, Surface* s, bool full = true) {
  if (c->keyboard_focus == s)
    return;
  uint32_t serial = wl_display_next_serial(c->display);
  bool field_closed = false;
  int64_t old_area = 0;
  c->offer_serial++;  // offers made before this focus can't be read any more
  Surface* old = c->keyboard_focus;
  if (old && Alive(old)) {
    field_closed = TextFieldOpen(old->owner);
    old_area = old->area;
    for (wl_resource* k : old->owner->keyboards)
      wl_keyboard_send_leave(k, serial, old->resource);
    for (wl_resource* t : old->owner->text_inputs)
      zwp_text_input_v3_send_leave(t, old->resource);
  }
  c->keyboard_focus = s;
  if (s) {
    if (full)
      SendSelectionOffer(c, s->owner);  // the selection goes before enter
    wl_array keys;
    wl_array_init(&keys);
    for (uint32_t key : full ? c->keys_down : std::set<uint32_t>()) {
      void* slot = wl_array_add(&keys, sizeof(uint32_t));
      if (slot)
        *static_cast<uint32_t*>(slot) = key;
    }
    for (wl_resource* k : s->owner->keyboards)
      wl_keyboard_send_enter(k, serial, s->resource, &keys);
    wl_array_release(&keys);
    if (full)
      SendModifiers(c, s);  // not a Ctrl held while working elsewhere
    for (wl_resource* t : s->owner->text_inputs)
      zwp_text_input_v3_send_enter(t, s->resource);
  }
  Flush(c);
  // Last: the embedder may call back in.
  if (field_closed && Callable(c) && c->cb.text_input)
    c->cb.text_input(c->cb.data, old_area, false, 0, 0, 0, 0);
}

static Surface* AreaToplevel(Impl* c, int64_t area) {
  auto it = c->areas.find(area);
  if (it == c->areas.end())
    return nullptr;
  Surface* s = it->second.toplevel;
  return s && s->mapped && Alive(s) ? s : nullptr;
}

void UpdateKeyboardFocus(Impl* c) {
  if (c->dying)
    return;
  if (!c->has_focus_area) {
    SetKeyboardFocus(c, nullptr);
    return;
  }
  Surface* popup = TopGrabPopup(c, c->focus_area);
  SetKeyboardFocus(c, popup ? popup : AreaToplevel(c, c->focus_area));
}

static Surface* HitTest(Impl* c,
                        int64_t area,
                        double x,
                        double y,
                        double* sx,
                        double* sy) {
  for (auto it = c->stack.rbegin(); it != c->stack.rend(); ++it) {
    Surface* s = *it;
    if (s->area != area || !Alive(s))
      continue;
    int ox, oy;
    BufferOrigin(s, &ox, &oy);
    double lx = x - ox, ly = y - oy;
    if (lx >= 0 && ly >= 0 && lx < LogicalW(s) && ly < LogicalH(s)) {
      *sx = lx;
      *sy = ly;
      return s;
    }
  }
  return nullptr;
}

static void PointerFrame(Surface* s) {
  for (wl_resource* p : s->owner->pointers)
    if (wl_resource_get_version(p) >= WL_POINTER_FRAME_SINCE_VERSION)
      wl_pointer_send_frame(p);
}

// The page under the pointer changed, or the fingers lifted.
static void ForgetFingers(Impl* c) {
  for (Impl::FingerAxis& f : c->finger)
    f = {};
}

static void SetPointerFocus(Impl* c, Surface* s, double sx, double sy) {
  if (c->pointer_focus == s)
    return;
  ForgetFingers(c);
  uint32_t serial = wl_display_next_serial(c->display);
  if (Surface* old = c->pointer_focus) {
    for (wl_resource* p : old->owner->pointers)
      wl_pointer_send_leave(p, serial, old->resource);
    PointerFrame(old);
  }
  c->pointer_focus = s;
  if (s) {
    for (wl_resource* p : s->owner->pointers)
      wl_pointer_send_enter(p, serial, s->resource, wl_fixed_from_double(sx),
                            wl_fixed_from_double(sy));
    PointerFrame(s);
  }
}

static void Motion(Impl* c) {
  double sx = 0, sy = 0;
  Surface* s;
  auto hold = c->holds.find(c->pointer_area);
  if (hold != c->holds.end()) {  // implicit grab
    s = hold->second.surface;
    int ox, oy;
    BufferOrigin(s, &ox, &oy);
    sx = c->px - ox;
    sy = c->py - oy;
  } else if (c->pointer_in) {
    s = HitTest(c, c->pointer_area, c->px, c->py, &sx, &sy);
  } else {
    s = nullptr;
  }
  if (s != c->pointer_focus) {
    SetPointerFocus(c, s, sx, sy);
  } else if (s) {
    for (wl_resource* p : s->owner->pointers)
      wl_pointer_send_motion(p, NowMs(), wl_fixed_from_double(sx),
                             wl_fixed_from_double(sy));
    PointerFrame(s);
  }
  Flush(c);
}

void RefreshPointer(Impl* c) {
  if (c->dying)
    return;
  Motion(c);
}

// Ends the holds on the surfaces that are `gone`.
template <typename Gone>
static void EndHolds(Impl* c, Gone gone) {
  for (auto it = c->holds.begin(); it != c->holds.end();)
    it = gone(it->second.surface) ? c->holds.erase(it) : std::next(it);
}

void ForgetClient(Impl* c, ClientState* cs) {
  bool field_closed = false;
  int64_t area = 0;
  if (c->keyboard_focus && c->keyboard_focus->owner == cs) {
    field_closed = TextFieldOpen(cs);
    area = c->keyboard_focus->area;
    c->keyboard_focus = nullptr;
  }
  if (c->pointer_focus && c->pointer_focus->owner == cs)
    c->pointer_focus = nullptr;
  EndHolds(c, [cs](Surface* held) { return held->owner == cs; });
  if (c->cursor_surface && c->cursor_surface->owner == cs)
    c->cursor_surface = nullptr;
  if (c->client_selection &&
      wl_resource_get_client(c->client_selection) == cs->client)
    c->client_selection = nullptr;
  if (field_closed && Callable(c) && c->cb.text_input)
    c->cb.text_input(c->cb.data, area, false, 0, 0, 0, 0);
}

void ForgetSurface(Impl* c, Surface* s) {
  if (c->pointer_focus == s)
    c->pointer_focus = nullptr;
  EndHolds(c, [s](Surface* held) { return held == s; });
  if (c->keyboard_focus == s) {
    c->keyboard_focus = nullptr;
    if (TextFieldOpen(s->owner) && Callable(c) && c->cb.text_input)
      c->cb.text_input(c->cb.data, s->area, false, 0, 0, 0, 0);
  }
  if (c->cursor_surface == s)
    c->cursor_surface = nullptr;
}

// popup_done for the popups sent Escape that are still there.
static gboolean FinishDismiss(gpointer data) {
  auto* c = static_cast<Impl*>(data);
  g_source_unref(c->dismiss_source);
  c->dismiss_source = nullptr;
  for (Surface* s : c->surfaces)
    if (s->escape_sent) {
      s->escape_sent = false;
      PopupDone(c, s);
    }
  Flush(c);
  return G_SOURCE_REMOVE;
}

// Closes the area's popups, newest first. A popup that holds a grab is
// first sent Escape, as a person would close it: WebKitGTK's <select> keeps
// its GTK grab when it is only told popup_done, and the helper's pages then
// lose every click. GDK hides a popup on popup_done before its queued keys
// are handled, so popup_done follows later, for clients that ignore Escape.
// In an area without keyboard focus the page gets the keyboard only for
// that Escape: no keys held, no clipboard offer, and focus goes back at once.
void DismissPopups(Impl* c, int64_t area) {
  std::vector<Surface*> popups;
  for (auto it = c->surfaces.rbegin(); it != c->surfaces.rend(); ++it) {
    Surface* s = *it;
    if (s->role == Role::Popup && s->role_resource && s->area == area &&
        !s->rejected && !s->dismissed && Alive(s))
      popups.push_back(s);
  }
  const bool focused = c->has_focus_area && c->focus_area == area;
  for (Surface* s : popups) {
    if (s->rejected)
      continue;  // closed with its parent meanwhile
    s->dismissed = true;
    if (!s->grab || !s->mapped || s->owner->keyboards.empty()) {
      PopupDone(c, s);
      continue;
    }
    SetKeyboardFocus(c, s, focused);
    for (bool pressed : {true, false}) {
      uint32_t serial = wl_display_next_serial(c->display);
      for (wl_resource* k : s->owner->keyboards)
        wl_keyboard_send_key(k, serial, NowMs(), KEY_ESC,
                             pressed ? WL_KEYBOARD_KEY_STATE_PRESSED
                                     : WL_KEYBOARD_KEY_STATE_RELEASED);
    }
    s->escape_sent = true;
    if (!c->dismiss_source && !c->dying) {
      c->dismiss_source = g_timeout_source_new(200);
      g_source_set_callback(c->dismiss_source, FinishDismiss, c, nullptr);
      g_source_attach(c->dismiss_source, c->context);
    }
  }
  UpdateKeyboardFocus(c);
  Flush(c);
}

// ---------------------------------------------------------------------------
// Input from the host

void Compositor::pointer_motion(int64_t area, double x, double y) {
  Impl* c = impl_.get();
  if (!std::isfinite(x) || !std::isfinite(y))
    return;
  c->pointer_area = area;
  c->pointer_in = true;
  c->px = x;
  c->py = y;
  Motion(c);
}

void Compositor::pointer_leave(int64_t area) {
  Impl* c = impl_.get();
  if (c->pointer_area != area || c->holds.count(area))
    return;
  c->pointer_in = false;
  SetPointerFocus(c, nullptr, 0, 0);
  Flush(c);
}

void Compositor::pointer_button(int64_t area, uint32_t button, bool pressed) {
  Impl* c = impl_.get();
  Surface* focus = c->pointer_focus;
  if (pressed && (!focus || focus->area != area) && TopGrabPopup(c, area)) {
    // Pressed outside the page's surfaces while a popup holds the grab.
    DismissPopups(c, area);
    return;
  }
  // Pressed: held by the surface under the pointer. Released: no longer
  // held, whether or not the page still has the pointer.
  const bool on_page = focus && focus->area == area;
  if (pressed && on_page) {
    if (c->has_focus_area)
      UpdateKeyboardFocus(c);
    if (focus != c->pointer_focus)
      return;  // the focus update unmapped it
    Impl::Hold& hold = c->holds[area];
    hold.surface = focus;
    hold.buttons.insert(button);
  } else if (!pressed) {
    auto hold = c->holds.find(area);
    if (hold != c->holds.end()) {
      hold->second.buttons.erase(button);
      if (hold->second.buttons.empty())
        c->holds.erase(hold);
    }
  }
  // A release goes on though it ends no hold: its popup may have closed
  // under the press, and the page has the pointer now. Never to another
  // page.
  if (!on_page)
    return;
  uint32_t serial = wl_display_next_serial(c->display);
  for (wl_resource* p : focus->owner->pointers)
    wl_pointer_send_button(p, serial, NowMs(), button,
                           pressed ? WL_POINTER_BUTTON_STATE_PRESSED
                                   : WL_POINTER_BUTTON_STATE_RELEASED);
  PointerFrame(focus);
  Flush(c);
  if (!pressed && c->pointer_area == area && !c->holds.count(area))
    Motion(c);
}

// A wheel: logical pixels, positive down/right. Sent as a wheel with
// discrete steps (one per 10 px, at least one), as a mouse wheel sends.
void Compositor::pointer_axis(int64_t area, double dx, double dy) {
  Impl* c = impl_.get();
  Surface* s = c->pointer_focus;
  if (!s || s->area != area || !std::isfinite(dx) || !std::isfinite(dy))
    return;
  auto steps = [](double d) -> int {
    if (d == 0)
      return 0;
    int n = (int)std::lround(std::fabs(d) / 10.0);
    n = std::max(1, std::min(n, 100));
    return d > 0 ? n : -n;
  };
  for (wl_resource* p : s->owner->pointers) {
    bool v5 = wl_resource_get_version(p) >= 5;
    if (v5)
      wl_pointer_send_axis_source(p, WL_POINTER_AXIS_SOURCE_WHEEL);
    for (auto [axis, d] :
         {std::make_pair(WL_POINTER_AXIS_VERTICAL_SCROLL, dy),
          std::make_pair(WL_POINTER_AXIS_HORIZONTAL_SCROLL, dx)}) {
      if (d == 0)
        continue;
      if (v5)
        wl_pointer_send_axis_discrete(p, axis, steps(d));
      wl_pointer_send_axis(p, NowMs(), axis, wl_fixed_from_double(d));
    }
  }
  PointerFrame(s);
  Flush(c);
}

// GTK 3 divides an axis value by 10, and WebKitGTK scrolls 40 px per unit of
// that for a touchpad, whatever the page's size (measured with 2.54.6; a
// wheel's step follows the size, AxisUnits).
constexpr double kAxisPerPixel = 10.0 / 40.0;

// Two fingers on a touchpad. No discrete steps: they would make a notch of
// the smallest move. Whole pixels only, the rest kept for the next move:
// WebKitGTK drops the part of a pixel from each. Each way is an event of
// its own: after two events that go both ways, WebKitGTK scrolls an element
// inside the page (not the page itself) only the way they mostly went.
void Compositor::pointer_finger_axis(int64_t area, double dx, double dy) {
  Impl* c = impl_.get();
  Surface* s = c->pointer_focus;
  if (!s || s->area != area || !std::isfinite(dx) || !std::isfinite(dy))
    return;
  double moved[2];
  for (auto [axis, d] :
       {std::make_pair(WL_POINTER_AXIS_VERTICAL_SCROLL, dy),
        std::make_pair(WL_POINTER_AXIS_HORIZONTAL_SCROLL, dx)}) {
    Impl::FingerAxis& f = c->finger[axis];
    f.rest += std::clamp<double>(d, -kMaxCoordinate, kMaxCoordinate);
    moved[axis] = std::round(f.rest);
    f.rest -= moved[axis];
    f.moved = f.moved || moved[axis] != 0;
  }
  for (uint32_t axis : {0u, 1u}) {
    if (moved[axis] == 0)
      continue;
    for (wl_resource* p : s->owner->pointers) {
      if (wl_resource_get_version(p) >= WL_POINTER_AXIS_SOURCE_SINCE_VERSION)
        wl_pointer_send_axis_source(p, WL_POINTER_AXIS_SOURCE_FINGER);
      wl_pointer_send_axis(p, NowMs(), axis,
                           wl_fixed_from_double(moved[axis] * kAxisPerPixel));
    }
    PointerFrame(s);
  }
  Flush(c);
}

// The fingers lifted: each axis they moved ends, and the page may coast.
void Compositor::pointer_finger_stop(int64_t area) {
  Impl* c = impl_.get();
  Surface* s = c->pointer_focus;
  if (!s || s->area != area)
    return;
  const bool moved[2] = {c->finger[0].moved, c->finger[1].moved};
  ForgetFingers(c);
  if (!moved[0] && !moved[1])
    return;
  for (wl_resource* p : s->owner->pointers) {
    if (wl_resource_get_version(p) < WL_POINTER_AXIS_STOP_SINCE_VERSION)
      continue;
    wl_pointer_send_axis_source(p, WL_POINTER_AXIS_SOURCE_FINGER);
    for (uint32_t axis : {0u, 1u})
      if (moved[axis])
        wl_pointer_send_axis_stop(p, NowMs(), axis);
  }
  PointerFrame(s);
  Flush(c);
}

void Compositor::keyboard_focus(int64_t area, bool focused) {
  Impl* c = impl_.get();
  if (focused) {
    c->focus_area = area;
    c->has_focus_area = true;
  } else if (c->has_focus_area && c->focus_area == area) {
    c->has_focus_area = false;
  }
  UpdateKeyboardFocus(c);
}

void Compositor::key(uint32_t evdev, bool pressed) {
  Impl* c = impl_.get();
  if (evdev > 0xffff)
    return;
  if (pressed)
    c->keys_down.insert(evdev);
  else
    c->keys_down.erase(evdev);
  xkb_state_update_key(c->xkb_state_, evdev + 8,
                       pressed ? XKB_KEY_DOWN : XKB_KEY_UP);
  Surface* s = c->keyboard_focus;
  if (!s)
    return;
  uint32_t serial = wl_display_next_serial(c->display);
  for (wl_resource* k : s->owner->keyboards)
    wl_keyboard_send_key(k, serial, NowMs(), evdev,
                         pressed ? WL_KEYBOARD_KEY_STATE_PRESSED
                                 : WL_KEYBOARD_KEY_STATE_RELEASED);
  SendModifiers(c, s);
  Flush(c);
}

static void SendRepeatInfo(Impl* c, wl_resource* k) {
  if (wl_resource_get_version(k) >= WL_KEYBOARD_REPEAT_INFO_SINCE_VERSION)
    wl_keyboard_send_repeat_info(k, c->repeat_rate, c->repeat_delay);
}

void Compositor::set_repeat_info(int32_t rate, int32_t delay) {
  Impl* c = impl_.get();
  rate = std::clamp(rate, 0, 1000);
  delay = std::clamp(delay, 0, 10000);
  if (rate == c->repeat_rate && delay == c->repeat_delay) return;
  c->repeat_rate = rate;
  c->repeat_delay = delay;
  for (auto& [id, cs] : c->clients)
    for (wl_resource* k : cs->keyboards) SendRepeatInfo(c, k);
  Flush(c);
}

void Compositor::set_locks(bool caps_lock, bool num_lock, uint32_t layout) {
  Impl* c = impl_.get();
  if (!c->xkb_state_) return;
  xkb_mod_mask_t locks = 0;
  for (auto [on, name] : {std::make_pair(caps_lock, XKB_MOD_NAME_CAPS),
                          std::make_pair(num_lock, XKB_MOD_NAME_NUM)}) {
    xkb_mod_index_t index = xkb_keymap_mod_get_index(c->keymap, name);
    if (on && index != XKB_MOD_INVALID) locks |= xkb_mod_mask_t{1} << index;
  }
  xkb_state* s = c->xkb_state_;
  const xkb_mod_mask_t depressed =
      xkb_state_serialize_mods(s, XKB_STATE_MODS_DEPRESSED);
  const xkb_mod_mask_t latched =
      xkb_state_serialize_mods(s, XKB_STATE_MODS_LATCHED);
  const xkb_layout_index_t locked_layout =
      xkb_state_serialize_layout(s, XKB_STATE_LAYOUT_LOCKED);
  if (locks == xkb_state_serialize_mods(s, XKB_STATE_MODS_LOCKED) &&
      layout == locked_layout)
    return;
  xkb_state_update_mask(
      s, depressed, latched, locks,
      xkb_state_serialize_layout(s, XKB_STATE_LAYOUT_DEPRESSED),
      xkb_state_serialize_layout(s, XKB_STATE_LAYOUT_LATCHED), layout);
  if (c->keyboard_focus && Alive(c->keyboard_focus)) {
    SendModifiers(c, c->keyboard_focus);
    Flush(c);
  }
}

// ---------------------------------------------------------------------------
// Keymap

static bool UseKeymap(Impl* c, xkb_keymap* keymap) {
  char* text = xkb_keymap_get_as_string(keymap, XKB_KEYMAP_FORMAT_TEXT_V1);
  if (!text)
    return false;
  size_t size = strlen(text) + 1;
  int fd = memfd_create("oc-keymap", MFD_CLOEXEC | MFD_ALLOW_SEALING);
  bool ok = fd >= 0 && write(fd, text, size) == (ssize_t)size;
  free(text);
  if (!ok) {
    if (fd >= 0)
      close(fd);
    return false;
  }
  // Clients map it: they must not be able to change it for the others.
  fcntl(fd, F_ADD_SEALS, F_SEAL_SHRINK | F_SEAL_GROW | F_SEAL_WRITE);
  if (c->keymap_fd >= 0)
    close(c->keymap_fd);
  if (c->xkb_state_)
    xkb_state_unref(c->xkb_state_);
  if (c->keymap)
    xkb_keymap_unref(c->keymap);
  c->keymap = keymap;
  c->xkb_state_ = xkb_state_new(keymap);
  c->keymap_fd = fd;
  c->keymap_size = size;
  c->keys_down.clear();
  return c->xkb_state_ != nullptr;
}

bool InitKeymap(Impl* c) {
  c->xkb = xkb_context_new(XKB_CONTEXT_NO_FLAGS);
  if (!c->xkb)
    return false;
  xkb_rule_names names = {"evdev", "pc105", "us", "", ""};
  xkb_keymap* keymap =
      xkb_keymap_new_from_names(c->xkb, &names, XKB_KEYMAP_COMPILE_NO_FLAGS);
  if (!keymap)
    return false;
  if (!UseKeymap(c, keymap)) {
    xkb_keymap_unref(keymap);
    return false;
  }
  return true;
}

void Compositor::set_keymap(const char* xkb_text) {
  Impl* c = impl_.get();
  if (!xkb_text || strlen(xkb_text) > (1 << 20))
    return;
  xkb_keymap* keymap = xkb_keymap_new_from_string(
      c->xkb, xkb_text, XKB_KEYMAP_FORMAT_TEXT_V1, XKB_KEYMAP_COMPILE_NO_FLAGS);
  if (!keymap) {
    OC_LOG("the host's keymap didn't compile: kept the current one");
    return;
  }
  if (!UseKeymap(c, keymap)) {
    xkb_keymap_unref(keymap);
    return;
  }
  for (auto& [id, cs] : c->clients)
    for (wl_resource* k : cs->keyboards)
      wl_keyboard_send_keymap(k, WL_KEYBOARD_KEYMAP_FORMAT_XKB_V1, c->keymap_fd,
                              c->keymap_size);
  if (c->keyboard_focus)
    SendModifiers(c, c->keyboard_focus);
  Flush(c);
}

// ---------------------------------------------------------------------------
// Data device (selection only). The host's clipboard is offered only to the
// page with the keyboard; only that page may set the selection.

struct Offer {
  Impl* c;
  ClientState* cs;
  std::shared_ptr<const std::string> text;  // the host's, shared
  uint64_t serial;                          // Impl::offer_serial when made
};

// Written only to a pipe or a socket (a regular file, on FUSE or slow
// storage, would block the app in write()), only from the newest offer,
// and only while its page has the keyboard.
static void OfferReceive(wl_client*, wl_resource* r, const char*, int32_t fd) {
  auto* offer = static_cast<Offer*>(wl_resource_get_user_data(r));
  Impl* c = offer->c;
  struct stat st;
  if (fstat(fd, &st) != 0 || !(S_ISFIFO(st.st_mode) || S_ISSOCK(st.st_mode))) {
    OC_LOG("client %d: a paste into something not a pipe: refused",
           offer->cs->id);
    close(fd);
    return;
  }
  Surface* focus = c->keyboard_focus;
  if (offer->serial != c->offer_serial || !offer->text || !focus ||
      focus->owner != offer->cs) {
    close(fd);
    return;
  }
  StartTransfer(c, fd, true, *offer->text);
}
static void OfferAccept(wl_client*, wl_resource*, uint32_t, const char*) {}
static void OfferFinish(wl_client*, wl_resource*) {}
static void OfferSetActions(wl_client*, wl_resource*, uint32_t, uint32_t) {}
static const struct wl_data_offer_interface kOfferImpl = {
    OfferAccept, OfferReceive, ResourceDestroy, OfferFinish, OfferSetActions};

static void SendSelectionOffer(Impl* c, ClientState* cs) {
  if (!cs->client || cs->gone)
    return;  // being destroyed
  for (wl_resource* d : cs->data_devices) {
    if (!c->host_selection) {
      wl_data_device_send_selection(d, nullptr);
      continue;
    }
    wl_resource* offer = wl_resource_create(
        cs->client, &wl_data_offer_interface, wl_resource_get_version(d), 0);
    if (!offer) {
      wl_client_post_no_memory(cs->client);
      return;
    }
    wl_resource_set_implementation(
        offer, &kOfferImpl,
        new Offer{c, cs, c->host_selection, c->offer_serial},
        [](wl_resource* res) {
          delete static_cast<Offer*>(wl_resource_get_user_data(res));
        });
    wl_data_device_send_data_offer(d, offer);
    for (const char* mime : {"text/plain;charset=utf-8", "text/plain",
                             "UTF8_STRING", "TEXT", "STRING"})
      wl_data_offer_send_offer(offer, mime);
    wl_data_device_send_selection(d, offer);
  }
}

void Compositor::set_host_selection(const char* text) {
  Impl* c = impl_.get();
  // The host owns the selection now: the page's source is replaced.
  if (c->client_selection) {
    wl_data_source_send_cancelled(c->client_selection);
    c->client_selection = nullptr;
  }
  size_t size = text ? strnlen(text, kMaxSelectionBytes + 1) : 0;
  c->host_selection = text && size <= kMaxSelectionBytes
                          ? std::make_shared<const std::string>(text, size)
                          : nullptr;
  c->offer_serial++;  // the older offers' text is out of date
  if (c->keyboard_focus && Alive(c->keyboard_focus))
    SendSelectionOffer(c, c->keyboard_focus->owner);
  Flush(c);
}

struct Source {
  Impl* c;
  std::vector<std::string> mimes;
};

static void SourceOffer(wl_client*, wl_resource* r, const char* mime) {
  auto* source = static_cast<Source*>(wl_resource_get_user_data(r));
  if (source->mimes.size() < kMaxMimeTypes)
    source->mimes.push_back(mime);
}
static void SourceSetActions(wl_client*, wl_resource*, uint32_t) {}
static const struct wl_data_source_interface kSourceImpl = {
    SourceOffer, ResourceDestroy, SourceSetActions};

// Drag and drop is not part of this version: a drag the page starts is
// called off at once, so the page hears its end (`dragend`, dropEffect
// `none`). Left alone it would hear none until it starts the next one. The
// pointer never leaves the page, as it would for a drag that goes on.
static void DeviceStartDrag(wl_client*,
                            wl_resource*,
                            wl_resource* source,
                            wl_resource*,
                            wl_resource*,
                            uint32_t) {
  // None is legal. Before version 3 `cancelled` only says that another
  // source replaced this one, and there is nothing else to say.
  if (!source ||
      wl_resource_get_version(source) < WL_DATA_SOURCE_ACTION_SINCE_VERSION)
    return;
  // The action first, or GTK reports the drag as a copy that worked.
  wl_data_source_send_action(source, WL_DATA_DEVICE_MANAGER_DND_ACTION_NONE);
  wl_data_source_send_cancelled(source);
}
static void DeviceSetSelection(wl_client*,
                               wl_resource* r,
                               wl_resource* source,
                               uint32_t) {
  ClientState* cs = ClientOfResource(r);
  Impl* c = cs->c;
  if (!c->keyboard_focus || c->keyboard_focus->owner != cs) {
    // A page without the keyboard doesn't get to change the clipboard.
    if (source)
      wl_data_source_send_cancelled(source);
    return;
  }
  if (c->client_selection && c->client_selection != source)
    wl_data_source_send_cancelled(c->client_selection);
  c->client_selection = source;
  if (!source)
    return;
  auto* data = static_cast<Source*>(wl_resource_get_user_data(source));
  for (const char* want :
       {"text/plain;charset=utf-8", "UTF8_STRING", "text/plain"}) {
    if (std::find(data->mimes.begin(), data->mimes.end(), want) ==
        data->mimes.end())
      continue;
    int fds[2];
    if (pipe2(fds, O_CLOEXEC) != 0)
      return;
    wl_data_source_send_send(source, want, fds[1]);
    close(fds[1]);
    StartTransfer(c, fds[0], false, std::string());
    return;
  }
}
static const struct wl_data_device_interface kDeviceImpl = {
    DeviceStartDrag, DeviceSetSelection, ResourceDestroy};

static void ManagerCreateSource(wl_client* client,
                                wl_resource* r,
                                uint32_t id) {
  ClientState* cs = ClientOfResource(r);
  wl_resource* s = wl_resource_create(client, &wl_data_source_interface,
                                      wl_resource_get_version(r), id);
  if (!s) {
    wl_client_post_no_memory(client);
    return;
  }
  wl_resource_set_implementation(
      s, &kSourceImpl, new Source{cs->c, {}}, [](wl_resource* res) {
        auto* d = static_cast<Source*>(wl_resource_get_user_data(res));
        if (d->c->client_selection == res)
          d->c->client_selection = nullptr;
        delete d;
      });
}
static void DeviceUnlink(wl_resource* r) {
  RemoveFrom(ClientOfResource(r)->data_devices, r);
}
static void ManagerGetDevice(wl_client* client,
                             wl_resource* r,
                             uint32_t id,
                             wl_resource*) {
  ClientState* cs = ClientOfResource(r);
  if ((int)cs->data_devices.size() >= cs->c->options.limits.max_input_objects) {
    KillClient(cs, "too many data devices");
    return;
  }
  wl_resource* d = wl_resource_create(client, &wl_data_device_interface,
                                      wl_resource_get_version(r), id);
  if (!d) {
    wl_client_post_no_memory(client);
    return;
  }
  wl_resource_set_implementation(d, &kDeviceImpl, cs, DeviceUnlink);
  cs->data_devices.push_back(d);
}
static const struct wl_data_device_manager_interface kManagerImpl = {
    ManagerCreateSource, ManagerGetDevice};

// ---------------------------------------------------------------------------
// Seat, pointer, keyboard, cursor

static ClientState* Lookup(Impl* c, wl_client* client) {
  for (auto& [id, cs] : c->clients)
    if (cs->client == client)
      return cs;
  return nullptr;
}

static wl_resource* Bind(wl_client* client,
                         void* data,
                         const wl_interface* interface,
                         uint32_t version,
                         uint32_t id,
                         const void* impl) {
  ClientState* cs = Lookup(static_cast<Impl*>(data), client);
  if (!cs) {
    wl_client_post_implementation_error(client, "unknown client");
    return nullptr;
  }
  wl_resource* r = wl_resource_create(client, interface, version, id);
  if (!r) {
    wl_client_post_no_memory(client);
    return nullptr;
  }
  wl_resource_set_implementation(r, impl, cs, nullptr);
  return r;
}

void SetCursorRole(wl_resource* pointer, Surface* s, int hot_x, int hot_y) {
  s->role = Role::Cursor;
  s->hot_x = hot_x;
  s->hot_y = hot_y;
  s->c->cursor_surface = s;
}

static void PointerSetCursor(wl_client*,
                             wl_resource* r,
                             uint32_t,
                             wl_resource* surface,
                             int32_t hx,
                             int32_t hy) {
  ClientState* cs = ClientOfResource(r);
  Impl* c = cs->c;
  Surface* focus = c->pointer_focus;
  // Only the page under the pointer sets its cursor.
  if (!focus || focus->owner != cs)
    return;
  if (!surface) {
    c->cursor_surface = nullptr;
    if (Callable(c) && c->cb.cursor)
      c->cb.cursor(c->cb.data, focus->area, nullptr, 0, 0, 0, 0, 1);
    return;
  }
  auto* s = static_cast<Surface*>(wl_resource_get_user_data(surface));
  if ((s->role != Role::None && s->role != Role::Cursor) || s->xdg_surface) {
    wl_resource_post_error(r, WL_POINTER_ERROR_ROLE,
                           "the surface has another role");
    return;
  }
  if (std::abs(hx) > kMaxCoordinate || std::abs(hy) > kMaxCoordinate)
    return;
  SetCursorRole(r, s, hx, hy);
}

bool CursorWanted(Impl* c, Surface* s) {
  Surface* focus = c->pointer_focus;
  return c->cursor_surface == s && focus && focus->owner == s->owner &&
         Alive(s) && Callable(c) && c->cb.cursor;
}

void ApplyCursor(Impl* c, Surface* s, const ShmBuffer* shm) {
  if (!CursorWanted(c, s))
    return;
  Surface* focus = c->pointer_focus;
  if (!shm) {
    c->cb.cursor(c->cb.data, focus->area, nullptr, 0, 0, 0, 0, 1);
    return;
  }
  std::vector<uint8_t> rgba;
  if (!ReadShmPixels(*shm, &rgba)) {
    KillClient(s->owner, "a cursor outside its pool's memory");
    return;
  }
  c->cb.cursor(c->cb.data, focus->area, rgba.data(), shm->width, shm->height,
               s->hot_x, s->hot_y, s->scale);
}

static const struct wl_pointer_interface kPointerImpl = {PointerSetCursor,
                                                         ResourceDestroy};
static const struct wl_keyboard_interface kKeyboardImpl = {ResourceDestroy};

static void PointerUnlink(wl_resource* r) {
  RemoveFrom(ClientOfResource(r)->pointers, r);
}
static void KeyboardUnlink(wl_resource* r) {
  RemoveFrom(ClientOfResource(r)->keyboards, r);
}

static void SeatGetPointer(wl_client* client, wl_resource* r, uint32_t id) {
  ClientState* cs = ClientOfResource(r);
  if ((int)cs->pointers.size() >= cs->c->options.limits.max_input_objects) {
    KillClient(cs, "too many pointers");
    return;
  }
  wl_resource* p = wl_resource_create(client, &wl_pointer_interface,
                                      wl_resource_get_version(r), id);
  if (!p) {
    wl_client_post_no_memory(client);
    return;
  }
  wl_resource_set_implementation(p, &kPointerImpl, cs, PointerUnlink);
  cs->pointers.push_back(p);
}
static void SeatGetKeyboard(wl_client* client, wl_resource* r, uint32_t id) {
  ClientState* cs = ClientOfResource(r);
  Impl* c = cs->c;
  if ((int)cs->keyboards.size() >= c->options.limits.max_input_objects) {
    KillClient(cs, "too many keyboards");
    return;
  }
  wl_resource* k = wl_resource_create(client, &wl_keyboard_interface,
                                      wl_resource_get_version(r), id);
  if (!k) {
    wl_client_post_no_memory(client);
    return;
  }
  wl_resource_set_implementation(k, &kKeyboardImpl, cs, KeyboardUnlink);
  cs->keyboards.push_back(k);
  wl_keyboard_send_keymap(k, WL_KEYBOARD_KEYMAP_FORMAT_XKB_V1, c->keymap_fd,
                          c->keymap_size);
  // The page's toolkit repeats a held key at the host's rate; the host
  // forwards no repeated presses of its own.
  SendRepeatInfo(c, k);
}
static void SeatGetTouch(wl_client*, wl_resource* r, uint32_t) {
  wl_resource_post_error(r, WL_SEAT_ERROR_MISSING_CAPABILITY, "no touch");
}
static const struct wl_seat_interface kSeatImpl = {
    SeatGetPointer, SeatGetKeyboard, SeatGetTouch, ResourceDestroy};

static void BindSeat(wl_client* client,
                     void* data,
                     uint32_t version,
                     uint32_t id) {
  wl_resource* r =
      Bind(client, data, &wl_seat_interface, version, id, &kSeatImpl);
  if (!r)
    return;
  wl_seat_send_capabilities(
      r, WL_SEAT_CAPABILITY_POINTER | WL_SEAT_CAPABILITY_KEYBOARD);
  if (version >= WL_SEAT_NAME_SINCE_VERSION)
    wl_seat_send_name(r, "seat0");
}

static void BindDataManager(wl_client* client,
                            void* data,
                            uint32_t version,
                            uint32_t id) {
  Bind(client, data, &wl_data_device_manager_interface, version, id,
       &kManagerImpl);
}

// ---------------------------------------------------------------------------
// Text input v3: the embedder learns where the focused page's field is.

struct TextInput {
  ClientState* cs;
  bool enabled = false, pending_enabled = false;
  int x = 0, y = 0, w = 0, h = 0;
};

static TextInput* Ti(wl_resource* r) {
  return static_cast<TextInput*>(wl_resource_get_user_data(r));
}
static void TiEnable(wl_client*, wl_resource* r) {
  Ti(r)->pending_enabled = true;
}
static void TiDisable(wl_client*, wl_resource* r) {
  Ti(r)->pending_enabled = false;
}
static void TiSurrounding(wl_client*,
                          wl_resource*,
                          const char*,
                          int32_t,
                          int32_t) {}
static void TiChangeCause(wl_client*, wl_resource*, uint32_t) {}
static void TiContentType(wl_client*, wl_resource*, uint32_t, uint32_t) {}
static void TiCursorRect(wl_client*,
                         wl_resource* r,
                         int32_t x,
                         int32_t y,
                         int32_t w,
                         int32_t h) {
  if (std::abs(x) > kMaxCoordinate || std::abs(y) > kMaxCoordinate || w < 0 ||
      h < 0 || w > kMaxCoordinate || h > kMaxCoordinate)
    return;
  TextInput* t = Ti(r);
  t->x = x;
  t->y = y;
  t->w = w;
  t->h = h;
}
static void TiCommit(wl_client*, wl_resource* r) {
  TextInput* t = Ti(r);
  Impl* c = t->cs->c;
  bool was = t->enabled;
  t->enabled = t->pending_enabled;
  Surface* focus = c->keyboard_focus;
  if (!focus || focus->owner != t->cs || !Callable(c) || !c->cb.text_input)
    return;
  if (t->enabled) {
    int ox, oy;
    BufferOrigin(focus, &ox, &oy);
    c->cb.text_input(c->cb.data, focus->area, true, ox + t->x, oy + t->y, t->w,
                     t->h);
  } else if (was) {
    c->cb.text_input(c->cb.data, focus->area, false, 0, 0, 0, 0);
  }
}
static bool TextFieldOpen(ClientState* cs) {
  for (wl_resource* r : cs->text_inputs)
    if (Ti(r)->enabled)
      return true;
  return false;
}

static const struct zwp_text_input_v3_interface kTiImpl = {
    ResourceDestroy, TiEnable,      TiDisable,    TiSurrounding,
    TiChangeCause,   TiContentType, TiCursorRect, TiCommit};

static void TimGetTextInput(wl_client* client,
                            wl_resource* r,
                            uint32_t id,
                            wl_resource*) {
  ClientState* cs = ClientOfResource(r);
  wl_resource* t = wl_resource_create(client, &zwp_text_input_v3_interface,
                                      wl_resource_get_version(r), id);
  if (!t) {
    wl_client_post_no_memory(client);
    return;
  }
  wl_resource_set_implementation(t, &kTiImpl, new TextInput{cs},
                                 [](wl_resource* res) {
                                   TextInput* ti = Ti(res);
                                   RemoveFrom(ti->cs->text_inputs, res);
                                   delete ti;
                                 });
  cs->text_inputs.push_back(t);
  Surface* focus = cs->c->keyboard_focus;
  if (focus && focus->owner == cs)
    zwp_text_input_v3_send_enter(t, focus->resource);
}
static const struct zwp_text_input_manager_v3_interface kTimImpl = {
    ResourceDestroy, TimGetTextInput};
static void BindTextInput(wl_client* client,
                          void* data,
                          uint32_t version,
                          uint32_t id) {
  Bind(client, data, &zwp_text_input_manager_v3_interface, version, id,
       &kTimImpl);
}

// ---------------------------------------------------------------------------

void CreateSeatGlobals(Impl* c) {
  wl_global_create(c->display, &wl_seat_interface, 5, c, BindSeat);
  wl_global_create(c->display, &wl_data_device_manager_interface, 3, c,
                   BindDataManager);
  wl_global_create(c->display, &zwp_text_input_manager_v3_interface, 1, c,
                   BindTextInput);
}

void FreeSeat(Impl* c) {
  while (!c->transfers.empty())
    EndTransfer(c->transfers.back());
  if (c->keymap_fd >= 0)
    close(c->keymap_fd);
  c->keymap_fd = -1;
  if (c->xkb_state_)
    xkb_state_unref(c->xkb_state_);
  if (c->keymap)
    xkb_keymap_unref(c->keymap);
  if (c->xkb)
    xkb_context_unref(c->xkb);
  c->xkb_state_ = nullptr;
  c->keymap = nullptr;
  c->xkb = nullptr;
}

}  // namespace oc
