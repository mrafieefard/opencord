// Lets `<audio>` and `<video>` play a plugin's files and Opencord's own on
// WebKitGTK (D109). This runs in the web process.
//
// WebKit's player loads only the schemes it knows (the app adds ours with
// `WEBKIT_GST_ALLOWED_URI_PROTOCOLS`). Its source element, `webkitwebsrc`,
// loads through WebKit's own loader, which reaches the app's handler as
// `fetch` does, but claims only http, https and blob and refuses any other
// address. So a subclass of it claims `opencord-plugin`, hands it the
// address as a `blob:` one of the same origin, which it takes, and the
// request is turned back before it is sent.
//
// Scripts can't use the disguise: WebKit loads a `blob:` address only for
// its own origin, and `fetch` and XHR of one don't pass through here. The
// canary test holds a framed website to that.

#include <gst/gst.h>
#include <webkit2/webkit-web-extension.h>

#include <cstring>
#include <string>

namespace {

constexpr const char* kOrigin = "opencord-plugin://";
constexpr const char* kDisguise = "blob:opencord-plugin://";
constexpr const char* kMarker = "/oc-media/";

gboolean (*source_set_uri)(GstURIHandler*, const gchar*, GError**) = nullptr;

// `opencord-plugin://<host>/<path>` →
// `blob:opencord-plugin://<host>/oc-media/<path>`.
gboolean set_uri(GstURIHandler* handler, const gchar* uri, GError** error) {
  if (uri == nullptr || !g_str_has_prefix(uri, kOrigin)) {
    return source_set_uri(handler, uri, error);
  }
  const char* host = uri + strlen(kOrigin);
  const char* path = strchr(host, '/');
  if (path == nullptr) return source_set_uri(handler, uri, error);
  std::string as = kDisguise + std::string(host, path) + kMarker + (path + 1);
  return source_set_uri(handler, as.c_str(), error);
}

const gchar* const* protocols(GType) {
  static const gchar* list[] = {"opencord-plugin", nullptr};
  return list;
}

// The interface starts as the parent's.
void uri_handler(gpointer iface, gpointer) {
  auto* handler = static_cast<GstURIHandlerInterface*>(iface);
  source_set_uri = handler->set_uri;
  handler->set_uri = set_uri;
  handler->get_protocols = protocols;
}

// A type is registered once for the process, whether or not what follows
// works.
bool done = false;

// Where any of this is missing (another WebKit), media elements fail as
// they would without it.
void register_source() {
  if (!gst_is_initialized()) return;
  g_autoptr(GstElementFactory) factory =
      gst_element_factory_find("webkitwebsrc");
  if (factory == nullptr) return;
  g_autoptr(GstPluginFeature) loaded =
      gst_plugin_feature_load(GST_PLUGIN_FEATURE(factory));
  if (loaded == nullptr) return;
  GType parent =
      gst_element_factory_get_element_type(GST_ELEMENT_FACTORY(loaded));
  GTypeQuery query;
  g_type_query(parent, &query);
  if (query.type == 0) return;
  done = true;
  GTypeInfo info = {};
  info.class_size = static_cast<guint16>(query.class_size);
  info.instance_size = static_cast<guint16>(query.instance_size);
  GType type = g_type_register_static(parent, "OpencordPluginSrc", &info,
                                      static_cast<GTypeFlags>(0));
  if (type == 0) return;
  const GInterfaceInfo handler = {uri_handler, nullptr, nullptr};
  g_type_add_interface_static(type, GST_TYPE_URI_HANDLER, &handler);
  gst_element_register(nullptr, "opencordpluginsrc", GST_RANK_PRIMARY, type);
}

// Before a document's first script. WebKit registers its elements when
// something first asks about media; asking costs about 10 ms.
void window_cleared(WebKitScriptWorld* world, WebKitWebPage*,
                    WebKitFrame* frame, gpointer) {
  if (done) return;
  g_autoptr(JSCContext) context =
      webkit_frame_get_js_context_for_script_world(frame, world);
  g_autoptr(JSCValue) asked = jsc_context_evaluate(
      context, "document.createElement('video').canPlayType('video/webm')", -1);
  register_source();
}

gboolean send_request(WebKitWebPage*, WebKitURIRequest* request,
                      WebKitURIResponse*, gpointer) {
  const char* uri = webkit_uri_request_get_uri(request);
  if (uri == nullptr || !g_str_has_prefix(uri, kDisguise)) return FALSE;
  const char* host = uri + strlen(kDisguise);
  const char* path = strchr(host, '/');
  if (path == nullptr || !g_str_has_prefix(path, kMarker)) return FALSE;
  std::string back =
      kOrigin + std::string(host, path) + "/" + (path + strlen(kMarker));
  webkit_uri_request_set_uri(request, back.c_str());
  return FALSE;
}

void page_created(WebKitWebExtension*, WebKitWebPage* page, gpointer) {
  g_signal_connect(page, "send-request", G_CALLBACK(send_request), nullptr);
}

}  // namespace

extern "C" __attribute__((visibility("default"))) void
webkit_web_extension_initialize(WebKitWebExtension* extension) {
  g_signal_connect(webkit_script_world_get_default(), "window-object-cleared",
                   G_CALLBACK(window_cleared), nullptr);
  g_signal_connect(extension, "page-created", G_CALLBACK(page_created),
                   nullptr);
}
