#include "my_application.h"

#include <flutter_linux/flutter_linux.h>

#include "flutter/generated_plugin_registrant.h"
#include "media_window.h"
#include "popout_window.h"
#include "window_channel.h"

struct _MyApplication {
  GtkApplication parent_instance;
  char** dart_entrypoint_arguments;
  // The one window; null until the first activation.
  GtkWindow* window;
};

G_DEFINE_TYPE(MyApplication, my_application, GTK_TYPE_APPLICATION)

// Called when first Flutter frame received.
static void first_frame_cb(MyApplication* self, FlView* view) {
  if (window_channel_starts_hidden()) return;
  gtk_widget_show(gtk_widget_get_toplevel(GTK_WIDGET(view)));
}

// Implements GApplication::activate.
static void my_application_activate(GApplication* application) {
  MyApplication* self = MY_APPLICATION(application);
  // A later launch (desktop UI plan §15): bring the window back instead of
  // opening a second one.
  if (self->window != nullptr) {
    window_channel_present(nullptr);
    return;
  }
  GtkWindow* window =
      GTK_WINDOW(gtk_application_window_new(GTK_APPLICATION(application)));
  self->window = window;
  gtk_window_set_title(window, "Opencord");
  // Before the view: its close handler would otherwise run first and quit.
  window_channel_watch_close(window);

  // Decorations and the RGBA visual (for the custom frame's rounded corners
  // and shadow) have to be set before the window is realized
  // (desktop UI plan §3.1).
  GdkScreen* screen = gtk_window_get_screen(window);
  GdkVisual* visual = gdk_screen_get_rgba_visual(screen);
  if (visual != nullptr && gdk_screen_is_composited(screen)) {
    gtk_widget_set_visual(GTK_WIDGET(window), visual);
    gtk_widget_set_app_paintable(GTK_WIDGET(window), TRUE);
  }

  // The app draws its own title bar on every desktop.
  gtk_window_set_decorated(window, FALSE);
  gtk_window_set_default_size(window, 1280, 800);

  g_autoptr(FlDartProject) project = fl_dart_project_new();
  fl_dart_project_set_dart_entrypoint_arguments(
      project, self->dart_entrypoint_arguments);

  FlView* view = fl_view_new(project);
  GdkRGBA background_color;
  // Transparent until the app configures the window.
  gdk_rgba_parse(&background_color, "#00000000");
  fl_view_set_background_color(view, &background_color);
  gtk_widget_show(GTK_WIDGET(view));
  // Plugin pages float over the Flutter view in this overlay (web apps
  // plan Task 5): the web area plugin finds it as the view's parent.
  GtkWidget* overlay = gtk_overlay_new();
  gtk_widget_show(overlay);
  gtk_container_add(GTK_CONTAINER(overlay), GTK_WIDGET(view));
  gtk_container_add(GTK_CONTAINER(window), overlay);

  // Show the window when Flutter renders.
  // Requires the view to be realized so we can start rendering.
  g_signal_connect_swapped(view, "first-frame", G_CALLBACK(first_frame_cb),
                           self);
  gtk_widget_realize(GTK_WIDGET(view));
  window_channel_draw_own_frame(window);

  fl_register_plugins(FL_PLUGIN_REGISTRY(view));
  window_channel_register(window, view);
  media_window_register(window, view);
  popout_window_register(window, view);

  // Dropped files (desktop_drop) come as a file list first. The plugin asks
  // for the document portal's transfer key first, then STRING. Plasma's
  // file manager offers all three, and neither of those two reliably
  // becomes a path: the key must be resolved through the portal, and
  // STRING carries bare paths the plugin drops. Sources that offer nothing
  // but the key still get through.
  GtkTargetList* targets = gtk_target_list_new(nullptr, 0);
  gtk_target_list_add_uri_targets(targets, 0);
  gtk_target_list_add(
      targets,
      gdk_atom_intern_static_string("application/vnd.portal.filetransfer"),
      GTK_TARGET_OTHER_APP, 0);
  gtk_drag_dest_set_target_list(GTK_WIDGET(view), targets);
  gtk_target_list_unref(targets);

  gtk_widget_grab_focus(GTK_WIDGET(view));
}

// Implements GApplication::open: opencord:// links handed over by a later
// launch. The window exists by then, since the first launch activates
// before it runs the main loop.
static void my_application_open(GApplication* application, GFile** files,
                                gint n_files, const gchar* hint) {
  MyApplication* self = MY_APPLICATION(application);
  if (self->window == nullptr) my_application_activate(application);
  for (gint i = 0; i < n_files; i++) {
    g_autofree gchar* uri = g_file_get_uri(files[i]);
    window_channel_present(uri);
  }
}

// Implements GApplication::local_command_line.
static gboolean my_application_local_command_line(GApplication* application,
                                                  gchar*** arguments,
                                                  int* exit_status) {
  MyApplication* self = MY_APPLICATION(application);
  // Strip out the first argument as it is the binary name.
  self->dart_entrypoint_arguments = g_strdupv(*arguments + 1);

  g_autoptr(GError) error = nullptr;
  if (!g_application_register(application, nullptr, &error)) {
    g_warning("Failed to register: %s", error->message);
    *exit_status = 1;
    return TRUE;
  }

  // Opencord is already running (desktop UI plan §15): hand it our links,
  // or just bring it forward, and quit. The first launch passes its own
  // links to the app as arguments.
  if (g_application_get_is_remote(application)) {
    g_autoptr(GPtrArray) links = g_ptr_array_new_with_free_func(g_object_unref);
    for (gchar** arg = *arguments + 1; *arg != nullptr; arg++) {
      if (g_str_has_prefix(*arg, "opencord:") ||
          g_str_has_prefix(*arg, "opencords:")) {
        g_ptr_array_add(links, g_file_new_for_uri(*arg));
      }
    }
    if (links->len > 0) {
      g_application_open(application, reinterpret_cast<GFile**>(links->pdata),
                         static_cast<gint>(links->len), "");
    } else {
      g_application_activate(application);
    }
    *exit_status = 0;
    return TRUE;
  }

  g_application_activate(application);
  *exit_status = 0;

  return TRUE;
}

// Implements GApplication::startup.
static void my_application_startup(GApplication* application) {
  // MyApplication* self = MY_APPLICATION(object);

  // Perform any actions required at application startup.

  G_APPLICATION_CLASS(my_application_parent_class)->startup(application);
}

// Implements GApplication::shutdown.
static void my_application_shutdown(GApplication* application) {
  // MyApplication* self = MY_APPLICATION(object);

  // Perform any actions required at application shutdown.

  G_APPLICATION_CLASS(my_application_parent_class)->shutdown(application);
}

// Implements GObject::dispose.
static void my_application_dispose(GObject* object) {
  MyApplication* self = MY_APPLICATION(object);
  g_clear_pointer(&self->dart_entrypoint_arguments, g_strfreev);
  G_OBJECT_CLASS(my_application_parent_class)->dispose(object);
}

static void my_application_class_init(MyApplicationClass* klass) {
  G_APPLICATION_CLASS(klass)->activate = my_application_activate;
  G_APPLICATION_CLASS(klass)->open = my_application_open;
  G_APPLICATION_CLASS(klass)->local_command_line =
      my_application_local_command_line;
  G_APPLICATION_CLASS(klass)->startup = my_application_startup;
  G_APPLICATION_CLASS(klass)->shutdown = my_application_shutdown;
  G_OBJECT_CLASS(klass)->dispose = my_application_dispose;
}

static void my_application_init(MyApplication* self) {}

// The application id, which is also the single-instance name. A profile
// (OPENCORD_PROFILE, for testing two users on one machine) gets its own, so
// it runs beside the normal app instead of handing over to it.
static gchar* application_id() {
  const gchar* profile = g_getenv("OPENCORD_PROFILE");
  if (profile == nullptr || *profile == '\0') return g_strdup(APPLICATION_ID);
  g_autoptr(GString) id = g_string_new(APPLICATION_ID ".profile_");
  for (const gchar* c = profile; *c != '\0'; c++) {
    g_string_append_c(id, g_ascii_isalnum(*c) ? *c : '_');
  }
  return g_strdup(id->str);
}

MyApplication* my_application_new() {
  // Set the program name to the application ID, which helps various systems
  // like GTK and desktop environments map this running application to its
  // corresponding .desktop file. This ensures better integration by allowing
  // the application to be recognized beyond its binary name.
  g_set_prgname(APPLICATION_ID);

  // Unique: a second launch hands over to the first (desktop UI plan §15).
  g_autofree gchar* id = application_id();
  return MY_APPLICATION(g_object_new(my_application_get_type(),
                                     "application-id", id, "flags",
                                     G_APPLICATION_HANDLES_OPEN, nullptr));
}
