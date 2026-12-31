#include "popout_window.h"

#include "window_channel.h"

#include <cstring>
#include <map>
#include <memory>
#include <string>

namespace {

// The least a window can be made.
constexpr int kMinWidth = 240;
constexpr int kMinHeight = 160;
constexpr int kDefaultWidth = 640;
constexpr int kDefaultHeight = 400;

struct Popouts;

struct Popout {
  Popouts* owner = nullptr;
  std::string id;
  GtkWindow* window = nullptr;
  FlView* view = nullptr;
  // Transparent space around the visible window for the frame's shadow
  // (0 without a compositor), and the part of it next to the window that
  // resizes it.
  int frame_margin = 0;
  int resize_band = 0;
  GdkWindowState state = static_cast<GdkWindowState>(0);
};

constexpr int kTiled = GDK_WINDOW_STATE_TILED | GDK_WINDOW_STATE_TOP_TILED |
                       GDK_WINDOW_STATE_RIGHT_TILED |
                       GDK_WINDOW_STATE_BOTTOM_TILED |
                       GDK_WINDOW_STATE_LEFT_TILED;

// Whether the window floats, and so has its frame: not maximized, tiled or
// fullscreen.
bool framed(const Popout* popout) {
  return (popout->state & (GDK_WINDOW_STATE_MAXIMIZED |
                           GDK_WINDOW_STATE_FULLSCREEN | kTiled)) == 0;
}

struct Popouts {
  GtkWindow* main = nullptr;
  FlView* main_view = nullptr;
  FlMethodChannel* channel = nullptr;
  // The open windows by the app's ids. A window takes itself out when it
  // is destroyed.
  std::map<std::string, std::unique_ptr<Popout>> windows;
};

FlValue* id_arguments(const std::string& id) {
  FlValue* map = fl_value_new_map();
  fl_value_set_string_take(map, "id", fl_value_new_string(id.c_str()));
  return map;
}

int int_arg(FlValue* args, const char* key, int fallback) {
  FlValue* value = fl_value_lookup_string(args, key);
  return value != nullptr && fl_value_get_type(value) == FL_VALUE_TYPE_INT
             ? static_cast<int>(fl_value_get_int(value))
             : fallback;
}

const char* string_arg(FlValue* args, const char* key) {
  FlValue* value = fl_value_lookup_string(args, key);
  return value != nullptr && fl_value_get_type(value) == FL_VALUE_TYPE_STRING
             ? fl_value_get_string(value)
             : nullptr;
}

// Tells the compositor where the visible window is, and lets clicks on the
// outer, shadow-only part of the margin go to whatever is behind.
void update_frame(Popout* popout) {
  GdkWindow* gdk_window = gtk_widget_get_window(GTK_WIDGET(popout->window));
  if (gdk_window == nullptr) return;
  const int margin = framed(popout) ? popout->frame_margin : 0;
  gdk_window_set_shadow_width(gdk_window, margin, margin, margin, margin);
  if (margin == 0) {
    gdk_window_input_shape_combine_region(gdk_window, nullptr, 0, 0);
    return;
  }
  const int inset = margin - popout->resize_band;
  const int width = gdk_window_get_width(gdk_window);
  const int height = gdk_window_get_height(gdk_window);
  cairo_rectangle_int_t rect = {inset, inset, width - 2 * inset,
                                height - 2 * inset};
  cairo_region_t* region = cairo_region_create_rectangle(&rect);
  gdk_window_input_shape_combine_region(gdk_window, region, 0, 0);
  cairo_region_destroy(region);
}

FlValue* status_value(const Popout* popout) {
  FlValue* map = fl_value_new_map();
  fl_value_set_string_take(
      map, "maximized",
      fl_value_new_bool((popout->state & GDK_WINDOW_STATE_MAXIMIZED) != 0));
  fl_value_set_string_take(
      map, "fullscreen",
      fl_value_new_bool((popout->state & GDK_WINDOW_STATE_FULLSCREEN) != 0));
  fl_value_set_string_take(map, "tiled",
                           fl_value_new_bool((popout->state & kTiled) != 0));
  fl_value_set_string_take(
      map, "focused",
      fl_value_new_bool((popout->state & GDK_WINDOW_STATE_FOCUSED) != 0));
  return map;
}

gboolean on_state(GtkWidget*, GdkEventWindowState* event, gpointer data) {
  auto* popout = static_cast<Popout*>(data);
  popout->state = event->new_window_state;
  update_frame(popout);
  g_autoptr(FlValue) args = status_value(popout);
  fl_value_set_string_take(args, "id", fl_value_new_string(popout->id.c_str()));
  fl_method_channel_invoke_method(popout->owner->channel, "status", args,
                                  nullptr, nullptr, nullptr);
  return FALSE;
}

// The system's close asks the app, which closes the window itself. Connected
// before the view: the view's own handler asks the app to exit and ends the
// signal.
gboolean on_delete(GtkWidget*, GdkEvent*, gpointer data) {
  auto* popout = static_cast<Popout*>(data);
  g_autoptr(FlValue) args = id_arguments(popout->id);
  fl_method_channel_invoke_method(popout->owner->channel, "closeRequested",
                                  args, nullptr, nullptr, nullptr);
  return TRUE;
}

gboolean on_configure(GtkWidget*, GdkEventConfigure* event, gpointer data) {
  auto* popout = static_cast<Popout*>(data);
  update_frame(popout);
  // The visible window's size, without the margin.
  const int margin = framed(popout) ? popout->frame_margin : 0;
  g_autoptr(FlValue) args = id_arguments(popout->id);
  fl_value_set_string_take(args, "width",
                           fl_value_new_int(event->width - 2 * margin));
  fl_value_set_string_take(args, "height",
                           fl_value_new_int(event->height - 2 * margin));
  fl_method_channel_invoke_method(popout->owner->channel, "resized", args,
                                  nullptr, nullptr, nullptr);
  return FALSE;
}

void on_destroy(GtkWidget*, gpointer data) {
  auto* popout = static_cast<Popout*>(data);
  Popouts* owner = popout->owner;
  const std::string id = popout->id;
  // Frees the popout; nothing of it is used after this.
  owner->windows.erase(id);
}

// What the app learns of a window it opened: its view, the shadow margin it
// has to draw around the window, and the window's state.
FlValue* opened_value(const Popout* popout) {
  FlValue* map = fl_value_new_map();
  fl_value_set_string_take(map, "view",
                           fl_value_new_int(fl_view_get_id(popout->view)));
  fl_value_set_string_take(map, "frameMargin",
                           fl_value_new_int(popout->frame_margin));
  fl_value_set_string_take(map, "status", status_value(popout));
  return map;
}

FlValue* open(Popouts* self, FlValue* args) {
  const char* id = string_arg(args, "id");
  if (id == nullptr) return nullptr;
  auto existing = self->windows.find(id);
  if (existing != self->windows.end()) {
    gtk_window_present(existing->second->window);
    return opened_value(existing->second.get());
  }
  const char* title = string_arg(args, "title");
  const int width = MAX(int_arg(args, "width", kDefaultWidth), kMinWidth);
  const int height = MAX(int_arg(args, "height", kDefaultHeight), kMinHeight);

  auto popout = std::make_unique<Popout>();
  popout->owner = self;
  popout->id = id;
  Popout* raw = popout.get();

  GtkWindow* window = GTK_WINDOW(gtk_window_new(GTK_WINDOW_TOPLEVEL));
  raw->window = window;
  // Before the view, whose own close handler would quit the app.
  g_signal_connect(window, "delete-event", G_CALLBACK(on_delete), raw);
  g_signal_connect(window, "destroy", G_CALLBACK(on_destroy), raw);
  GtkApplication* application = gtk_window_get_application(self->main);
  if (application != nullptr) gtk_window_set_application(window, application);
  gtk_window_set_title(window, title != nullptr ? title : "Opencord");
  // The app draws the frame, as the main window's: undecorated, on a
  // transparent window where the desktop composites, with a margin round
  // the visible window for its shadow.
  gtk_window_set_decorated(window, FALSE);
  GdkScreen* screen = gtk_window_get_screen(window);
  GdkVisual* visual = gdk_screen_get_rgba_visual(screen);
  const bool transparent = visual != nullptr && gdk_screen_is_composited(screen);
  if (transparent) {
    gtk_widget_set_visual(GTK_WIDGET(window), visual);
    gtk_widget_set_app_paintable(GTK_WIDGET(window), TRUE);
  }
  raw->frame_margin = transparent ? int_arg(args, "frameMargin", 0) : 0;
  raw->resize_band = transparent ? int_arg(args, "resizeBand", 0) : 0;
  const int margin = raw->frame_margin;
  GdkGeometry hints = {};
  hints.min_width = kMinWidth + 2 * margin;
  hints.min_height = kMinHeight + 2 * margin;
  gtk_window_set_geometry_hints(window, nullptr, &hints, GDK_HINT_MIN_SIZE);
  gtk_window_set_default_size(window, width + 2 * margin, height + 2 * margin);
  // The window manager places it, as it would any new window.
  gtk_window_set_position(window, GTK_WIN_POS_NONE);

  FlView* view = fl_view_new_for_engine(fl_view_get_engine(self->main_view));
  raw->view = view;
  GdkRGBA clear = {0, 0, 0, 0};
  if (transparent) fl_view_set_background_color(view, &clear);
  gtk_widget_show(GTK_WIDGET(view));
  gtk_container_add(GTK_CONTAINER(window), GTK_WIDGET(view));
  gtk_widget_add_events(GTK_WIDGET(window), GDK_STRUCTURE_MASK);
  g_signal_connect(window, "configure-event", G_CALLBACK(on_configure), raw);
  g_signal_connect(window, "window-state-event", G_CALLBACK(on_state), raw);

  // Undecorated is not enough on Wayland: KWin would add its own frame.
  gtk_widget_realize(GTK_WIDGET(window));
  window_channel_draw_own_frame(window);
  update_frame(raw);

  self->windows[raw->id] = std::move(popout);
  gtk_widget_show(GTK_WIDGET(window));
  gtk_window_present(window);
  return opened_value(raw);
}

void act_on_window(Popout* popout, const char* method, FlValue* args) {
  GtkWindow* window = popout->window;
  GdkEvent* press = window_channel_last_press();
  if (strcmp(method, "close") == 0) {
    // Destroying erases the entry: nothing of it is used after.
    gtk_widget_destroy(GTK_WIDGET(window));
  } else if (strcmp(method, "focus") == 0) {
    gtk_window_present(window);
  } else if (strcmp(method, "minimize") == 0) {
    gtk_window_iconify(window);
  } else if (strcmp(method, "toggleMaximize") == 0) {
    if (popout->state & GDK_WINDOW_STATE_MAXIMIZED) {
      gtk_window_unmaximize(window);
    } else {
      gtk_window_maximize(window);
    }
  } else if (strcmp(method, "startDrag") == 0) {
    if (press == nullptr) return;
    gtk_window_begin_move_drag(window, static_cast<gint>(press->button.button),
                               static_cast<gint>(press->button.x_root),
                               static_cast<gint>(press->button.y_root),
                               press->button.time);
  } else if (strcmp(method, "startResize") == 0) {
    if (press == nullptr) return;
    gtk_window_begin_resize_drag(
        window, window_channel_edge(string_arg(args, "edge")),
        static_cast<gint>(press->button.button),
        static_cast<gint>(press->button.x_root),
        static_cast<gint>(press->button.y_root), press->button.time);
  } else if (strcmp(method, "showWindowMenu") == 0) {
    GdkWindow* gdk_window = gtk_widget_get_window(GTK_WIDGET(window));
    if (gdk_window != nullptr && press != nullptr) {
      gdk_window_show_window_menu(gdk_window, press);
    }
  }
}

bool is_window_method(const char* method) {
  static const char* const names[] = {"close",         "focus",
                                      "minimize",      "toggleMaximize",
                                      "startDrag",     "startResize",
                                      "showWindowMenu"};
  for (const char* name : names) {
    if (strcmp(method, name) == 0) return true;
  }
  return false;
}

void method_call_cb(FlMethodChannel*, FlMethodCall* call, gpointer data) {
  auto* self = static_cast<Popouts*>(data);
  const gchar* method = fl_method_call_get_name(call);
  FlValue* args = fl_method_call_get_args(call);
  if (args == nullptr || fl_value_get_type(args) != FL_VALUE_TYPE_MAP) {
    fl_method_call_respond_not_implemented(call, nullptr);
    return;
  }
  g_autoptr(FlValue) result = nullptr;
  if (strcmp(method, "open") == 0) {
    result = open(self, args);
  } else if (is_window_method(method)) {
    const char* id = string_arg(args, "id");
    auto found = id == nullptr ? self->windows.end() : self->windows.find(id);
    if (found != self->windows.end()) {
      act_on_window(found->second.get(), method, args);
    }
  } else {
    fl_method_call_respond_not_implemented(call, nullptr);
    return;
  }
  fl_method_call_respond_success(call, result, nullptr);
}

}  // namespace

void popout_window_register(GtkWindow* main_window, FlView* main_view) {
  // Lives as long as the process, like the main window.
  static Popouts instance;
  Popouts* self = &instance;
  self->main = main_window;
  self->main_view = main_view;
  FlEngine* engine = fl_view_get_engine(main_view);
  g_autoptr(FlStandardMethodCodec) codec = fl_standard_method_codec_new();
  self->channel = fl_method_channel_new(fl_engine_get_binary_messenger(engine),
                                        "dev.opencord/popout_window",
                                        FL_METHOD_CODEC(codec));
  fl_method_channel_set_method_call_handler(self->channel, method_call_cb,
                                            self, nullptr);
}
