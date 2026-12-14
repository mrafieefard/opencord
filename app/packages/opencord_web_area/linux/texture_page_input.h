// The app window's side of the pages drawn inside Flutter (texture_page.h):
// which page has the keyboard, the keys, the host's keymap and repeat, the
// clipboard and the cursor.
//
// Keys. Handlers on the toplevel window's key-press-event and
// key-release-event run before GTK gives a key to the focused widget
// (Flutter's view). While a page has the keyboard (SetKeyboardArea), the
// window is active and its GTK focus is on Flutter's view, a key pressed
// goes to the page, as an evdev code, and stops there; the app's
// shortcuts come back from the page's helper (`shortcut` events). A key's
// release goes where its press went. The host's repeated presses are
// dropped: the page's toolkit repeats at the host's rate. When the page
// loses the keyboard the keys it holds are released to it, and their
// releases, when they come, go nowhere.
//
// Clipboard: what a page copies becomes the app's clipboard text; the
// app's clipboard text, whoever set it, is offered to the page with the
// keyboard (the compositor cancels the page's own selection then).
//
// Cursor: the page's cursor image is set on the toplevel's window while the
// pointer is over the page (the compositor reports only then); Flutter's
// region over a page doesn't set one (MouseCursor.uncontrolled), and sets
// its own again when the pointer leaves.
//
// Everything here runs on the GLib main context and never iterates it.
#pragma once

#include <flutter_linux/flutter_linux.h>
#include <gtk/gtk.h>
#include <stdint.h>

#include <functional>
#include <memory>
#include <optional>
#include <set>
#include <string>

#include "texture_page_keymap.h"

namespace oc {

class Compositor;

// Flutter's pointer, in the compositor's terms. AxisUnits: a scroll of
// `pixels` logical pixels along a page side of `side` pixels, in
// wl_pointer axis units. EvdevButton: one of Flutter's button bits as an
// evdev button (0: none).
double AxisUnits(double pixels, int side);
uint32_t EvdevButton(int64_t bit);

class HostInput {
 public:
  // `changed`: whether the window can give keys to a page changed (it was
  // activated or deactivated, or its GTK focus moved).
  HostInput(FlView* view, Compositor* compositor, std::function<void()> changed,
            std::function<void(const std::string&)> log);
  ~HostInput();
  HostInput(const HostInput&) = delete;
  HostInput& operator=(const HostInput&) = delete;

  // The page of `area` has the keyboard from now on (none: no page). The
  // page that had it closes its popups, is given the release of every key
  // it holds, and loses the keyboard.
  void SetKeyboardArea(std::optional<int64_t> area);
  std::optional<int64_t> keyboard_area() const { return area_; }

  // Whether keys pressed now could go to a page: the window is active and
  // its GTK focus is Flutter's view (not a floating page's).
  bool WindowTakesKeys() const;
  // Gives Flutter's view the window's GTK focus (a page drawn in it takes
  // the keyboard from a floating page).
  void FocusView();

  // The compositor's callbacks.
  void Cursor(int64_t area, const uint8_t* rgba, int width, int height,
              int hot_x, int hot_y, int scale);
  void SelectionText(const char* text);

 private:
  static gboolean OnKey(GtkWidget* window, GdkEventKey* event, gpointer data);
  static gboolean OnFocusOut(GtkWidget* window, GdkEvent* event, gpointer data);
  static void OnWindowChanged(GObject* window, GParamSpec*, gpointer data);
  static void OnSetFocus(GtkWindow* window, GtkWidget* widget, gpointer data);
  static void OnKeysChanged(GdkKeymap* keymap, gpointer data);
  static void OnOwnerChange(GtkClipboard* clipboard, GdkEvent*, gpointer data);

  bool Press(GdkEventKey* event);
  bool Release(GdkEventKey* event);
  // The page with the keyboard gets the release of each key it holds.
  void ReleasePageKeys();
  // The host's keymap and repeat to the compositor, where they changed.
  void SendKeymap();
  void SendLocks(guint group);
  void AskClipboard();

  FlView* view_;
  GtkWindow* window_ = nullptr;  // weak
  Compositor* compositor_;
  std::function<void()> changed_;
  std::function<void(const std::string&)> log_;
  std::unique_ptr<HostKeymap> keymap_;
  std::string keymap_sent_;
  int32_t rate_sent_ = -1, delay_sent_ = -1;
  GdkKeymap* gdk_keymap_ = nullptr;
  GtkClipboard* clipboard_ = nullptr;
  // Lets a clipboard answer that comes after this is gone find nothing.
  std::shared_ptr<HostInput*> alive_;

  std::optional<int64_t> area_;
  // Where each key held now went: to the page with the keyboard, or to the
  // app; and the keys a page was released from while still held.
  std::set<uint32_t> page_keys_, app_keys_, eaten_;
};

}  // namespace oc
