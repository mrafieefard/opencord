// The app window's side of the pages drawn inside Flutter: keyboard,
// keymap, clipboard and cursor (texture_page_input.h).

#include "texture_page_input.h"

#include <cairo.h>
#include <linux/input-event-codes.h>

#include <algorithm>
#include <cmath>
#include <cstring>
#include <vector>

#include "oc_compositor.h"

namespace oc {

// GTK 3 divides an axis value by 10 into its scroll delta, and WebKitGTK,
// as GTK's own scrolled windows, scrolls floor(side^(2/3)) pixels per unit
// of that delta (measured: 132 px for a 120 px wheel at a 300 px tall page
// with a fixed 40 px step, 186 px at 500 px; exactly 120 with this). So a
// page moves as far as the app's own lists do for the same wheel.
double AxisUnits(double pixels, int side) {
  const double step = std::floor(std::pow(std::max(side, 1), 2.0 / 3.0));
  return pixels * 10.0 / std::max(step, 1.0);
}

uint32_t EvdevButton(int64_t bit) {
  switch (bit) {
    case 0x01:  // kPrimaryButton (and a touch or pen contact)
      return BTN_LEFT;
    case 0x02:  // kSecondaryButton
      return BTN_RIGHT;
    case 0x04:  // kTertiaryButton
      return BTN_MIDDLE;
    case 0x08:  // kBackMouseButton
      return BTN_SIDE;
    case 0x10:  // kForwardMouseButton
      return BTN_EXTRA;
    default:
      return 0;
  }
}

HostInput::HostInput(FlView* view, Compositor* compositor,
                     std::function<void()> changed,
                     std::function<void(const std::string&)> log)
    : view_(view),
      compositor_(compositor),
      changed_(std::move(changed)),
      log_(std::move(log)),
      alive_(std::make_shared<HostInput*>(this)) {
  GtkWidget* top = gtk_widget_get_toplevel(GTK_WIDGET(view_));
  if (GTK_IS_WINDOW(top)) {
    window_ = GTK_WINDOW(top);
    g_object_add_weak_pointer(G_OBJECT(window_),
                              reinterpret_cast<gpointer*>(&window_));
    // Before GtkWindow's own handler, which gives the key to its focus.
    g_signal_connect(window_, "key-press-event", G_CALLBACK(OnKey), this);
    g_signal_connect(window_, "key-release-event", G_CALLBACK(OnKey), this);
    g_signal_connect(window_, "focus-out-event", G_CALLBACK(OnFocusOut), this);
    g_signal_connect(window_, "notify::is-active", G_CALLBACK(OnWindowChanged),
                     this);
    g_signal_connect(window_, "set-focus", G_CALLBACK(OnSetFocus), this);
  } else {
    log_("pages drawn inside: Flutter's view has no window; they get no keys");
  }
  GdkDisplay* display = gtk_widget_get_display(GTK_WIDGET(view_));
  keymap_ = HostKeymap::create(display);
  if (!keymap_)
    log_(
        "pages drawn inside: the host's keymap can't be read; pages type "
        "with a US keymap");
  gdk_keymap_ = gdk_keymap_get_for_display(display);
  g_signal_connect(gdk_keymap_, "keys-changed", G_CALLBACK(OnKeysChanged),
                   this);
  SendKeymap();
  clipboard_ = gtk_clipboard_get_for_display(display, GDK_SELECTION_CLIPBOARD);
  g_signal_connect(clipboard_, "owner-change", G_CALLBACK(OnOwnerChange), this);
  AskClipboard();
}

HostInput::~HostInput() {
  *alive_ = nullptr;
  if (window_ != nullptr) {
    g_signal_handlers_disconnect_by_data(window_, this);
    g_object_remove_weak_pointer(G_OBJECT(window_),
                                 reinterpret_cast<gpointer*>(&window_));
  }
  g_signal_handlers_disconnect_by_data(gdk_keymap_, this);
  g_signal_handlers_disconnect_by_data(clipboard_, this);
}

bool HostInput::WindowTakesKeys() const {
  if (window_ == nullptr || !gtk_window_is_active(window_)) return false;
  GtkWidget* focus = gtk_window_get_focus(window_);
  return focus == nullptr || focus == GTK_WIDGET(view_) ||
         gtk_widget_is_ancestor(focus, GTK_WIDGET(view_));
}

void HostInput::FocusView() {
  if (window_ == nullptr) return;
  GtkWidget* focus = gtk_window_get_focus(window_);
  if (focus != GTK_WIDGET(view_) &&
      (focus == nullptr || !gtk_widget_is_ancestor(focus, GTK_WIDGET(view_))))
    gtk_widget_grab_focus(GTK_WIDGET(view_));
}

void HostInput::SetKeyboardArea(std::optional<int64_t> area) {
  if (area == area_) return;
  if (area_) {
    // Its popups close while it still has the keyboard (oc_compositor.h,
    // "Focus"), then it lets go of what it holds.
    compositor_->dismiss_popups(*area_);
    ReleasePageKeys();
    compositor_->keyboard_focus(*area_, false);
  }
  area_ = area;
  if (area_) {
    if (keymap_) keymap_->Refresh();
    SendKeymap();
    SendLocks(0);
    compositor_->keyboard_focus(*area_, true);
  }
}

void HostInput::ReleasePageKeys() {
  for (uint32_t key : page_keys_) {
    compositor_->key(key, false);
    eaten_.insert(key);
  }
  page_keys_.clear();
}

void HostInput::SendKeymap() {
  if (!keymap_) return;
  if (!keymap_->keymap().empty() && keymap_->keymap() != keymap_sent_) {
    keymap_sent_ = keymap_->keymap();
    // The compositor forgets the keys held with its old keymap.
    compositor_->set_keymap(keymap_sent_.c_str());
  }
  if (keymap_->rate() >= 0 &&
      (keymap_->rate() != rate_sent_ || keymap_->delay() != delay_sent_)) {
    rate_sent_ = keymap_->rate();
    delay_sent_ = keymap_->delay();
    compositor_->set_repeat_info(rate_sent_, delay_sent_);
  }
}

void HostInput::SendLocks(guint group) {
  compositor_->set_locks(gdk_keymap_get_caps_lock_state(gdk_keymap_),
                         gdk_keymap_get_num_lock_state(gdk_keymap_), group);
}

bool HostInput::Press(GdkEventKey* event) {
  const uint32_t key = event->hardware_keycode - 8;
  // The host repeating a key: the page's toolkit repeats its own, and the
  // app gets the host's repeats of its keys as before.
  if (page_keys_.count(key) || eaten_.count(key)) return true;
  if (app_keys_.count(key)) return false;
  if (!area_ || !WindowTakesKeys()) {
    app_keys_.insert(key);
    return false;
  }
  page_keys_.insert(key);
  SendLocks(event->group);
  compositor_->key(key, true);
  return true;
}

bool HostInput::Release(GdkEventKey* event) {
  const uint32_t key = event->hardware_keycode - 8;
  if (page_keys_.erase(key)) {
    compositor_->key(key, false);
    return true;
  }
  if (eaten_.erase(key)) return true;
  app_keys_.erase(key);
  return false;
}

gboolean HostInput::OnKey(GtkWidget*, GdkEventKey* event, gpointer data) {
  auto* self = static_cast<HostInput*>(data);
  if (event->hardware_keycode < 8) return FALSE;
  // A keymap that changed comes before the key it changes.
  if (self->keymap_ && self->area_) {
    self->keymap_->Refresh();
    self->SendKeymap();
  }
  const bool taken =
      event->type == GDK_KEY_PRESS ? self->Press(event) : self->Release(event);
  return taken ? TRUE : FALSE;
}

gboolean HostInput::OnFocusOut(GtkWidget*, GdkEvent*, gpointer data) {
  auto* self = static_cast<HostInput*>(data);
  // The releases of what is held now go to another window.
  if (self->area_) {
    self->ReleasePageKeys();
  }
  self->eaten_.clear();
  self->app_keys_.clear();
  self->page_keys_.clear();
  self->changed_();
  return FALSE;
}

void HostInput::OnWindowChanged(GObject*, GParamSpec*, gpointer data) {
  static_cast<HostInput*>(data)->changed_();
}

void HostInput::OnSetFocus(GtkWindow*, GtkWidget*, gpointer data) {
  static_cast<HostInput*>(data)->changed_();
}

void HostInput::OnKeysChanged(GdkKeymap*, gpointer data) {
  auto* self = static_cast<HostInput*>(data);
  if (!self->keymap_) return;
  self->keymap_->Invalidate();
  self->keymap_->Refresh();
  self->SendKeymap();
}

// --- Clipboard ---------------------------------------------------------------

void HostInput::SelectionText(const char* text) {
  if (clipboard_ == nullptr || text == nullptr) return;
  // The app's clipboard changes; its owner-change offers the same text
  // back to the page, so the compositor's next focus offers what is
  // really there.
  gtk_clipboard_set_text(clipboard_, text, -1);
}

void HostInput::AskClipboard() {
  gtk_clipboard_request_text(
      clipboard_,
      [](GtkClipboard*, const gchar* text, gpointer data) {
        auto* alive = static_cast<std::shared_ptr<HostInput*>*>(data);
        HostInput* self = **alive;
        delete alive;
        if (self == nullptr) return;
        self->compositor_->set_host_selection(text);
      },
      new std::shared_ptr<HostInput*>(alive_));
}

void HostInput::OnOwnerChange(GtkClipboard*, GdkEvent*, gpointer data) {
  static_cast<HostInput*>(data)->AskClipboard();
}

// --- Cursor ------------------------------------------------------------------

void HostInput::Cursor(int64_t, const uint8_t* rgba, int width, int height,
                       int hot_x, int hot_y, int scale) {
  if (window_ == nullptr) return;
  GdkWindow* window = gtk_widget_get_window(GTK_WIDGET(window_));
  if (window == nullptr) return;
  GdkDisplay* display = gdk_window_get_display(window);
  GdkCursor* cursor = nullptr;
  if (rgba == nullptr || width <= 0 || height <= 0) {
    cursor = gdk_cursor_new_for_display(display, GDK_BLANK_CURSOR);
  } else {
    // An image for fewer pixels a point than the window has is scaled up
    // here, each pixel to a square: GDK would smooth it, blurring its
    // edges. Up to 4× (GDK's own scales).
    const int page_scale = std::max(scale, 1);
    const int window_scale = gtk_widget_get_scale_factor(GTK_WIDGET(window_));
    const int f = window_scale > page_scale && window_scale % page_scale == 0
                      ? std::min(window_scale / page_scale, 4)
                      : 1;
    cairo_surface_t* surface =
        cairo_image_surface_create(CAIRO_FORMAT_ARGB32, width * f, height * f);
    if (cairo_surface_status(surface) != CAIRO_STATUS_SUCCESS) {
      cairo_surface_destroy(surface);
      return;
    }
    cairo_surface_flush(surface);
    uint8_t* out = cairo_image_surface_get_data(surface);
    const int stride = cairo_image_surface_get_stride(surface);
    // Premultiplied RGBA bytes to cairo's premultiplied native-endian ARGB.
    for (int y = 0; y < height * f; y++) {
      const uint8_t* in = rgba + static_cast<size_t>(y / f) * width * 4;
      auto* row = reinterpret_cast<uint32_t*>(out + y * stride);
      for (int x = 0; x < width * f; x++) {
        const uint8_t* p = in + (x / f) * 4;
        row[x] = (uint32_t{p[3]} << 24) | (uint32_t{p[0]} << 16) |
                 (uint32_t{p[1]} << 8) | p[2];
      }
    }
    cairo_surface_mark_dirty(surface);
    const double s = page_scale * f;
    cairo_surface_set_device_scale(surface, s, s);
    // The hotspot is in the image's logical pixels, as the page gave it.
    cursor = gdk_cursor_new_from_surface(display, surface, hot_x, hot_y);
    cairo_surface_destroy(surface);
  }
  if (cursor == nullptr) return;
  gdk_window_set_cursor(window, cursor);
  g_object_unref(cursor);
}

}  // namespace oc
