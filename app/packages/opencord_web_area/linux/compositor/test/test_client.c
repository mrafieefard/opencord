// The compositor tests' well-behaved client: the trial's helper, a GTK 3
// window with a WebKitGTK 4.1 view per page, run on the compositor's private
// connection (WAYLAND_SOCKET, GDK_BACKEND=wayland).
//
// usage: oc_compositor_test_client AREA URL [AREA URL]...
//   AREA is the page's area number, or "none" for a toplevel without one.
//
// Each window's app_id is set as the real helper sets it: the program name
// at the moment the window is first shown (GTK 3 sends g_get_prgname() with
// the toplevel's initial commit).
//
// stdout: "PAGE <area> <json>" for every window.webkit.messageHandlers.oc
// message, and "CLIENT closed <area>" when the compositor closes a window.
//
// Pages draw in software (the same path with or without a GPU; CI has none),
// unless OC_TEST_GPU=1: then WebKit and GTK draw on the GPU, and their frames
// come as dmabufs where the compositor offers them.
#include <gdk/gdkwayland.h>
#include <gtk/gtk.h>
#include <stdio.h>
#include <string.h>
#include <webkit2/webkit2.h>

static void on_message(WebKitUserContentManager* manager,
                       WebKitJavascriptResult* result,
                       gpointer label) {
  JSCValue* value = webkit_javascript_result_get_js_value(result);
  char* json = jsc_value_to_json(value, 0);
  printf("PAGE %s %s\n", (const char*)label, json ? json : "null");
  fflush(stdout);
  g_free(json);
}

static gboolean on_delete(GtkWidget* window, GdkEvent* event, gpointer label) {
  printf("CLIENT closed %s\n", (const char*)label);
  fflush(stdout);
  return FALSE;  // destroy this window only; the others go on
}

static void open_page(const char* label, const char* url) {
  char app_id[64];
  if (strcmp(label, "none") == 0)
    snprintf(app_id, sizeof(app_id), "oc-test-client");
  else
    snprintf(app_id, sizeof(app_id), "opencord-area-%s", label);
  g_set_prgname(app_id);

  GtkWidget* window = gtk_window_new(GTK_WINDOW_TOPLEVEL);
  gtk_window_set_decorated(GTK_WINDOW(window), FALSE);
  gtk_window_set_default_size(GTK_WINDOW(window), 640, 480);

  WebKitUserContentManager* content = webkit_user_content_manager_new();
  webkit_user_content_manager_register_script_message_handler(content, "oc");
  g_signal_connect(content, "script-message-received::oc",
                   G_CALLBACK(on_message), (gpointer)label);
  const gboolean gpu = g_strcmp0(g_getenv("OC_TEST_GPU"), "1") == 0;
  WebKitSettings* settings = webkit_settings_new_with_settings(
      "enable-developer-extras", FALSE, "hardware-acceleration-policy",
      gpu ? WEBKIT_HARDWARE_ACCELERATION_POLICY_ALWAYS
          : WEBKIT_HARDWARE_ACCELERATION_POLICY_NEVER,
      NULL);
  GtkWidget* web =
      GTK_WIDGET(g_object_new(WEBKIT_TYPE_WEB_VIEW, "user-content-manager",
                              content, "settings", settings, NULL));
  gtk_container_add(GTK_CONTAINER(window), web);
  g_signal_connect(window, "delete-event", G_CALLBACK(on_delete),
                   (gpointer)label);
  webkit_web_view_load_uri(WEBKIT_WEB_VIEW(web), url);
  gtk_widget_show_all(window);
  gtk_widget_grab_focus(web);
}

int main(int argc, char** argv) {
  gtk_init(&argc, &argv);
  if (!GDK_IS_WAYLAND_DISPLAY(gdk_display_get_default())) {
    fprintf(stderr, "test client: not on Wayland, refusing to run\n");
    return 2;
  }
  if (argc < 3 || (argc - 1) % 2 != 0) {
    fprintf(stderr, "usage: %s AREA URL [AREA URL]...\n", argv[0]);
    return 64;
  }
  for (int i = 1; i + 1 < argc; i += 2)
    open_page(argv[i], argv[i + 1]);
  // Ends when the compositor drops the connection (GDK exits) or is killed.
  gtk_main();
  return 0;
}
