// A plugin page in WebKitGTK (web apps plan Task 5, design §9.1): one
// WebKitWebView per area in the runner's GtkOverlay, one WebKitWebContext
// per storage id, the page's origin served through the app.
//
// The page reaches nothing on its own: its scheme's requests go to the
// app; navigation stays in its origin (a web link becomes `openLink`);
// WebRTC, media capture, the clipboard, downloads, permissions, new
// windows and element fullscreen are off; dialogs and the file chooser go
// through the app.
//
// Maps and when their entries leave: `contexts` (storage dir → context and
// how many views use it) drops a context with its last view; each view's
// `fetches`, `dialogs`, `choosers`, `snapshots` and `notes` drop an entry
// when it's answered, timed out (fetches, 30 s; notes, their script's wait
// and 100 ms) or the view is destroyed (all of them answered or ended
// then).

#include <cairo.h>
#include <dlfcn.h>
#include <gtk/gtk.h>
#include <libsoup/soup.h>
#include <webkit2/webkit2.h>

#include <cstring>
#include <map>
#include <string>
#include <vector>

#include "../oc_web_abi.h"

namespace {

constexpr const char* kScheme = "opencord-plugin";
// A request the app hasn't answered by then ends with an error.
constexpr guint kFetchTimeoutS = 30;
// How long WebKit's own snapshot may take before the view is drawn from the
// UI process's last frame instead (a page paused by its own dialog can't
// draw).
constexpr guint kSnapshotWaitMs = 250;
// How much longer than its script's own wait a note waits for the script:
// a page paused by its own dialog runs none.
constexpr guint kNoteGraceMs = 100;

struct Context {
  WebKitWebContext* context;
  int views;
};

std::map<std::string, Context>& contexts() {
  static std::map<std::string, Context> map;
  return map;
}

struct Fetch {
  WebKitURISchemeRequest* request;
  guint timeout;
};

struct Snapshot;
struct Note;

}  // namespace

struct OcWeb {
  int64_t area;
  std::string storage_dir;
  std::string origin;  // opencord-plugin://<host>
  const OcWebEvents* events;
  void* ctx;
  GtkWidget* overlay;
  WebKitWebView* view;
  // The overlay's child: a clipping container at the visible part of the
  // frame, holding the view laid out at the whole frame (a page scrolled
  // half out of sight is cropped, not reflowed).
  GtkWidget* clip;
  GdkRectangle frame;
  GdkRectangle clip_rect;
  double top_radius = 0;
  double bottom_radius = 0;
  bool interactive = true;
  gint64 last_press_us;
  std::vector<OcWebShortcut> shortcuts;
  uint64_t next_id;
  std::map<uint64_t, Fetch> fetches;
  std::map<uint64_t, WebKitScriptDialog*> dialogs;
  std::map<uint64_t, WebKitFileChooserRequest*> choosers;
  std::vector<Snapshot*> snapshots;
  std::vector<Note*> notes;
  gulong child_position_handler;
};

namespace {

int64_t since_press(OcWeb* web) {
  if (web->last_press_us == 0) return -1;
  return (g_get_monotonic_time() - web->last_press_us) / 1000;
}

bool same_origin(OcWeb* web, const char* uri) {
  if (uri == nullptr) return false;
  size_t length = web->origin.size();
  return strncmp(uri, web->origin.c_str(), length) == 0 &&
         (uri[length] == '/' || uri[length] == '\0' || uri[length] == '?' ||
          uri[length] == '#');
}

// Whether `uri` is a page of the origin: `<origin>/…`.
bool under_origin(OcWeb* web, const char* uri) {
  return uri != nullptr &&
         strncmp(uri, web->origin.c_str(), web->origin.size()) == 0 &&
         uri[web->origin.size()] == '/';
}

bool is_web_link(const char* uri) {
  return uri != nullptr && (g_str_has_prefix(uri, "https://") ||
                            g_str_has_prefix(uri, "http://"));
}

// Whether the page may show `uri` in a frame: any website over https.
bool frameable(const char* uri) {
// Before 2.40 WebKit can't say which answer is the page's own, so nothing
// off the origin is let through at all.
#if WEBKIT_CHECK_VERSION(2, 40, 0)
  return uri != nullptr && g_str_has_prefix(uri, "https://");
#else
  return false;
#endif
}

// --- The page's requests ---------------------------------------------------

OcWeb* web_of(WebKitWebView* view) {
  if (view == nullptr) return nullptr;
  return static_cast<OcWeb*>(g_object_get_data(G_OBJECT(view), "oc-web"));
}

void end_request(WebKitURISchemeRequest* request, const char* why) {
  g_autoptr(GError) error =
      g_error_new_literal(G_IO_ERROR, G_IO_ERROR_FAILED, why);
  webkit_uri_scheme_request_finish_error(request, error);
}

gboolean fetch_timed_out(gpointer data) {
  auto* pair = static_cast<std::pair<OcWeb*, uint64_t>*>(data);
  OcWeb* web = pair->first;
  auto found = web->fetches.find(pair->second);
  if (found != web->fetches.end()) {
    end_request(found->second.request, "the app didn't answer in time");
    g_object_unref(found->second.request);
    web->fetches.erase(found);
  }
  return G_SOURCE_REMOVE;
}

void scheme_request(WebKitURISchemeRequest* request, gpointer) {
  OcWeb* web = web_of(webkit_uri_scheme_request_get_web_view(request));
  if (web == nullptr) {
    end_request(request, "no area");
    return;
  }
  uint64_t id = ++web->next_id;
  auto* pair = new std::pair<OcWeb*, uint64_t>(web, id);
  guint timeout = g_timeout_add_seconds_full(
      G_PRIORITY_DEFAULT, kFetchTimeoutS, fetch_timed_out, pair,
      [](gpointer data) {
        delete static_cast<std::pair<OcWeb*, uint64_t>*>(data);
      });
  web->fetches[id] = Fetch{
      static_cast<WebKitURISchemeRequest*>(g_object_ref(request)), timeout};
  // The page's `Range`: Dart answers a piece of a file with it.
  SoupMessageHeaders* asked = webkit_uri_scheme_request_get_http_headers(request);
  const char* range =
      asked != nullptr ? soup_message_headers_get_one(asked, "Range") : nullptr;
  // WebKit's media source asks for stream titles; nothing else of its does.
  // A page may send the header itself: it then gets more of its own file at
  // once, never one over the size sent whole.
  const bool media =
      asked != nullptr &&
      soup_message_headers_get_one(asked, "Icy-Metadata") != nullptr;
  web->events->fetch(web->ctx, web->area, id,
                     webkit_uri_scheme_request_get_uri(request), range,
                     media ? 1 : 0);
}

void answer_fetch(OcWeb* web, uint64_t id, int status,
                  const char* const* names, const char* const* values,
                  int n_headers, const uint8_t* body, size_t length,
                  const char* file_path, int64_t file_offset,
                  int64_t file_length) {
  auto found = web->fetches.find(id);
  if (found == web->fetches.end()) return;
  WebKitURISchemeRequest* request = found->second.request;
  g_source_remove(found->second.timeout);
  web->fetches.erase(found);
  if (status < 0) {
    end_request(request, "the app couldn't answer");
    g_object_unref(request);
    return;
  }
  g_autoptr(GInputStream) stream = nullptr;
  gint64 size = 0;
  if (file_path != nullptr) {
    // Streamed from disk: a big file never sits in memory whole.
    g_autoptr(GFile) file = g_file_new_for_path(file_path);
    g_autoptr(GError) error = nullptr;
    GFileInputStream* opened = g_file_read(file, nullptr, &error);
    if (opened == nullptr) {
      end_request(request, error->message);
      g_object_unref(request);
      return;
    }
    g_autoptr(GFileInfo) info = g_file_input_stream_query_info(
        opened, G_FILE_ATTRIBUTE_STANDARD_SIZE, nullptr, nullptr);
    const gint64 total = info != nullptr ? g_file_info_get_size(info) : -1;
    if (file_offset >= 0 &&
        (total < 0 || file_offset + file_length < total)) {
      // A piece: WebKit keeps whatever it's given until the page reads it,
      // so only the piece is sent (at most 8 MB, Dart's rule).
      g_autoptr(GFileInputStream) whole = opened;
      gsize got = 0;
      auto* piece =
          static_cast<guint8*>(g_malloc(file_length > 0 ? file_length : 1));
      if (!g_seekable_seek(G_SEEKABLE(whole), file_offset, G_SEEK_SET, nullptr,
                           &error) ||
          !g_input_stream_read_all(G_INPUT_STREAM(whole), piece, file_length,
                                   &got, nullptr, &error)) {
        g_free(piece);
        end_request(request, error->message);
        g_object_unref(request);
        return;
      }
      g_autoptr(GBytes) bytes = g_bytes_new_take(piece, got);
      stream = g_memory_input_stream_new_from_bytes(bytes);
      size = static_cast<gint64>(got);
    } else if (file_offset > 0 &&
               !g_seekable_seek(G_SEEKABLE(opened), file_offset, G_SEEK_SET,
                                nullptr, &error)) {
      g_object_unref(opened);
      end_request(request, error->message);
      g_object_unref(request);
      return;
    } else {
      // The whole file, or all the rest of it: streamed from disk.
      size = file_offset > 0 ? total - file_offset : total;
      stream = G_INPUT_STREAM(opened);
    }
  } else {
    g_autoptr(GBytes) bytes = g_bytes_new(body, length);
    stream = g_memory_input_stream_new_from_bytes(bytes);
    size = static_cast<gint64>(length);
  }
  g_autoptr(WebKitURISchemeResponse) response =
      webkit_uri_scheme_response_new(stream, size);
  webkit_uri_scheme_response_set_status(response, static_cast<guint>(status),
                                        nullptr);
  SoupMessageHeaders* headers =
      soup_message_headers_new(SOUP_MESSAGE_HEADERS_RESPONSE);
  for (int i = 0; i < n_headers; i++) {
    soup_message_headers_append(headers, names[i], values[i]);
    if (g_ascii_strcasecmp(names[i], "Content-Type") == 0) {
      webkit_uri_scheme_response_set_content_type(response, values[i]);
    }
  }
  // Takes the headers.
  webkit_uri_scheme_response_set_http_headers(response, headers);
  webkit_uri_scheme_request_finish_with_response(request, response);
  g_object_unref(request);
}

// Where the media extension is: beside this library, in the app's bundle.
// Empty when it wasn't built.
std::string extensions_dir() {
  Dl_info self;
  if (dladdr(reinterpret_cast<void*>(&extensions_dir), &self) == 0 ||
      self.dli_fname == nullptr) {
    return "";
  }
  g_autofree gchar* lib = g_path_get_dirname(self.dli_fname);
  g_autofree gchar* dir =
      g_build_filename(lib, "opencord_web_extensions", nullptr);
  return g_file_test(dir, G_FILE_TEST_IS_DIR) ? dir : "";
}

WebKitWebContext* context_for(const std::string& dir) {
  auto found = contexts().find(dir);
  if (found != contexts().end()) {
    found->second.views++;
    return found->second.context;
  }
  g_autofree gchar* data = g_build_filename(dir.c_str(), "data", nullptr);
  g_autofree gchar* cache = g_build_filename(dir.c_str(), "cache", nullptr);
  g_autoptr(WebKitWebsiteDataManager) manager =
      WEBKIT_WEBSITE_DATA_MANAGER(g_object_new(
          WEBKIT_TYPE_WEBSITE_DATA_MANAGER, "base-data-directory", data,
          "base-cache-directory", cache, nullptr));
  WebKitWebContext* context =
      webkit_web_context_new_with_website_data_manager(manager);
  const std::string extensions = extensions_dir();
  if (!extensions.empty()) {
    webkit_web_context_set_web_extensions_directory(context,
                                                    extensions.c_str());
  }
  // Before any web process starts; there's no unsandboxed fallback.
  webkit_web_context_set_sandbox_enabled(context, TRUE);
  webkit_web_context_set_cache_model(context,
                                     WEBKIT_CACHE_MODEL_DOCUMENT_VIEWER);
  webkit_web_context_register_uri_scheme(context, kScheme, scheme_request,
                                         nullptr, nullptr);
  WebKitSecurityManager* security =
      webkit_web_context_get_security_manager(context);
  webkit_security_manager_register_uri_scheme_as_secure(security, kScheme);
  webkit_security_manager_register_uri_scheme_as_cors_enabled(security,
                                                              kScheme);
  g_signal_connect(context, "download-started",
                   G_CALLBACK(+[](WebKitWebContext*, WebKitDownload* download,
                                  gpointer) { webkit_download_cancel(download); }),
                   nullptr);
  contexts()[dir] = Context{context, 1};
  return context;
}

void release_context(const std::string& dir) {
  auto found = contexts().find(dir);
  if (found == contexts().end()) return;
  if (--found->second.views > 0) return;
  g_object_unref(found->second.context);
  contexts().erase(found);
}

// --- Navigation, windows, permissions --------------------------------------

// Where the page wanted to go, away from itself: a web link is offered to
// the app, anything else is blocked.
void leaving(OcWeb* web, const char* uri) {
  if (is_web_link(uri)) {
    web->events->open_link(web->ctx, web->area, uri, since_press(web));
  } else {
    web->events->navigation_blocked(web->ctx, web->area,
                                    uri != nullptr ? uri : "");
  }
}

gboolean decide_policy(WebKitWebView*, WebKitPolicyDecision* decision,
                       WebKitPolicyDecisionType type, gpointer data) {
  auto* web = static_cast<OcWeb*>(data);
  switch (type) {
    case WEBKIT_POLICY_DECISION_TYPE_NAVIGATION_ACTION:
    case WEBKIT_POLICY_DECISION_TYPE_NEW_WINDOW_ACTION: {
      WebKitNavigationAction* action =
          webkit_navigation_policy_decision_get_navigation_action(
              WEBKIT_NAVIGATION_POLICY_DECISION(decision));
      const char* uri =
          webkit_uri_request_get_uri(webkit_navigation_action_get_request(action));
      // A frame's navigation can't be told from the page's own here. An
      // https website is let through, and refused below if the answer turns
      // out to be for the page itself (or in `load_failed` if none comes).
      if (type == WEBKIT_POLICY_DECISION_TYPE_NAVIGATION_ACTION &&
          (same_origin(web, uri) || frameable(uri))) {
        webkit_policy_decision_use(decision);
        return TRUE;
      }
      leaving(web, uri);
      webkit_policy_decision_ignore(decision);
      return TRUE;
    }
    case WEBKIT_POLICY_DECISION_TYPE_RESPONSE: {
#if WEBKIT_CHECK_VERSION(2, 40, 0)
      // The page itself never leaves its origin.
      auto* answer = WEBKIT_RESPONSE_POLICY_DECISION(decision);
      if (webkit_response_policy_decision_is_main_frame_main_resource(
              answer)) {
        const char* uri = webkit_uri_request_get_uri(
            webkit_response_policy_decision_get_request(answer));
        if (!same_origin(web, uri)) {
          leaving(web, uri);
          webkit_policy_decision_ignore(decision);
          return TRUE;
        }
      }
#endif
      // What the engine can't show would be a download.
      if (!webkit_response_policy_decision_is_mime_type_supported(
              WEBKIT_RESPONSE_POLICY_DECISION(decision))) {
        webkit_policy_decision_ignore(decision);
        return TRUE;
      }
      return FALSE;
    }
    default:
      return FALSE;
  }
}

gboolean refuse_permission(WebKitWebView*, WebKitPermissionRequest* request,
                           gpointer) {
  webkit_permission_request_deny(request);
  return TRUE;
}

// `window.open` asks for a window, not for a navigation, so `decide_policy`
// never hears of it. No window is made.
GtkWidget* no_window(WebKitWebView*, WebKitNavigationAction* action,
                     gpointer data) {
  leaving(static_cast<OcWeb*>(data),
          webkit_uri_request_get_uri(
              webkit_navigation_action_get_request(action)));
  return nullptr;
}

gboolean refuse_fullscreen(WebKitWebView*, gpointer) { return TRUE; }

// --- Dialogs and the file chooser ------------------------------------------

gboolean script_dialog(WebKitWebView*, WebKitScriptDialog* dialog,
                       gpointer data) {
  auto* web = static_cast<OcWeb*>(data);
  const char* kind = nullptr;
  switch (webkit_script_dialog_get_dialog_type(dialog)) {
    case WEBKIT_SCRIPT_DIALOG_ALERT:
      kind = "alert";
      break;
    case WEBKIT_SCRIPT_DIALOG_CONFIRM:
      kind = "confirm";
      break;
    case WEBKIT_SCRIPT_DIALOG_PROMPT:
      kind = "prompt";
      break;
    case WEBKIT_SCRIPT_DIALOG_BEFORE_UNLOAD_CONFIRM:
      // Never shown: the page may always be left.
      webkit_script_dialog_confirm_set_confirmed(dialog, TRUE);
      return TRUE;
  }
  uint64_t id = ++web->next_id;
  web->dialogs[id] = webkit_script_dialog_ref(dialog);
  const char* default_text =
      webkit_script_dialog_get_dialog_type(dialog) == WEBKIT_SCRIPT_DIALOG_PROMPT
          ? webkit_script_dialog_prompt_get_default_text(dialog)
          : nullptr;
  web->events->dialog(web->ctx, web->area, id, kind,
                      webkit_script_dialog_get_message(dialog), default_text);
  return TRUE;
}

void finish_dialog(WebKitScriptDialog* dialog, bool ok, const char* text) {
  switch (webkit_script_dialog_get_dialog_type(dialog)) {
    case WEBKIT_SCRIPT_DIALOG_CONFIRM:
    case WEBKIT_SCRIPT_DIALOG_BEFORE_UNLOAD_CONFIRM:
      webkit_script_dialog_confirm_set_confirmed(dialog, ok);
      break;
    case WEBKIT_SCRIPT_DIALOG_PROMPT:
      // Not set, the prompt answers null.
      if (ok) webkit_script_dialog_prompt_set_text(dialog, text ? text : "");
      break;
    case WEBKIT_SCRIPT_DIALOG_ALERT:
      break;
  }
  webkit_script_dialog_close(dialog);
  webkit_script_dialog_unref(dialog);
}

void answer_dialog(OcWeb* web, uint64_t id, int ok, const char* text) {
  auto found = web->dialogs.find(id);
  if (found == web->dialogs.end()) return;
  WebKitScriptDialog* dialog = found->second;
  web->dialogs.erase(found);
  finish_dialog(dialog, ok != 0, text);
}

gboolean run_file_chooser(WebKitWebView*, WebKitFileChooserRequest* request,
                          gpointer data) {
  auto* web = static_cast<OcWeb*>(data);
  uint64_t id = ++web->next_id;
  web->choosers[id] =
      static_cast<WebKitFileChooserRequest*>(g_object_ref(request));
  std::vector<const char*> accept;
  const gchar* const* types = webkit_file_chooser_request_get_mime_types(request);
  for (int i = 0; types != nullptr && types[i] != nullptr; i++) {
    accept.push_back(types[i]);
  }
  web->events->choose_files(
      web->ctx, web->area, id, accept.data(), static_cast<int>(accept.size()),
      webkit_file_chooser_request_get_select_multiple(request) ? 1 : 0);
  return TRUE;
}

void answer_files(OcWeb* web, uint64_t id, const char* const* paths, int n) {
  auto found = web->choosers.find(id);
  if (found == web->choosers.end()) return;
  WebKitFileChooserRequest* request = found->second;
  web->choosers.erase(found);
  if (n <= 0) {
    webkit_file_chooser_request_cancel(request);
  } else {
    std::vector<const char*> list(paths, paths + n);
    list.push_back(nullptr);
    webkit_file_chooser_request_select_files(request, list.data());
  }
  g_object_unref(request);
}

// --- Loading and messages ---------------------------------------------------

void load_changed(WebKitWebView*, WebKitLoadEvent event, gpointer data) {
  auto* web = static_cast<OcWeb*>(data);
  if (event == WEBKIT_LOAD_FINISHED) web->events->loaded(web->ctx, web->area);
}

gboolean load_failed(WebKitWebView*, WebKitLoadEvent, gchar* uri,
                     GError* error, gpointer data) {
  auto* web = static_cast<OcWeb*>(data);
  // A navigation the policy refused isn't a failure of the page.
  if (g_error_matches(error, WEBKIT_POLICY_ERROR,
                      WEBKIT_POLICY_ERROR_FRAME_LOAD_INTERRUPTED_BY_POLICY_CHANGE) ||
      g_error_matches(error, WEBKIT_NETWORK_ERROR,
                      WEBKIT_NETWORK_ERROR_CANCELLED)) {
    return TRUE;
  }
  // A link to a website that didn't answer: the page is still there, and
  // the link is offered like any other.
  if (!same_origin(web, uri)) {
    leaving(web, uri);
    return TRUE;
  }
  web->events->load_failed(web->ctx, web->area, error->message);
  return TRUE;
}

void process_gone(WebKitWebView*, WebKitWebProcessTerminationReason,
                  gpointer data) {
  auto* web = static_cast<OcWeb*>(data);
  web->events->process_gone(web->ctx, web->area);
}

// WebKitGTK doesn't say which frame posted a message, and a handler of the
// page's own world is there for every frame, a framed website's too. So the
// handler lives in a world of its own that no page script sees, and only the
// plugin's top page gets a way to it: what the bridge finds as the handler
// raises an event on the document, which a script in that world passes on. A
// framed document can't raise events on another's.
constexpr const char* kWorld = "opencord";

constexpr const char* kRelay = R"JS((() => {
  const handler = window.webkit.messageHandlers.opencord;
  document.addEventListener('opencord-post',
      (event) => handler.postMessage(event.detail));
})();)JS";

constexpr const char* kPageHandler = R"JS((() => {
  const dispatch = document.dispatchEvent.bind(document);
  const Post = CustomEvent;
  const opencord = Object.freeze({
    postMessage(message) {
      dispatch(new Post('opencord-post', {detail: message}));
    },
  });
  window.webkit = {messageHandlers: {opencord}};
})();)JS";

void add_script(WebKitUserContentManager* content, const char* source,
                WebKitUserContentInjectedFrames frames) {
  g_autoptr(WebKitUserScript) script = webkit_user_script_new(
      source, frames, WEBKIT_USER_SCRIPT_INJECT_AT_DOCUMENT_START, nullptr,
      nullptr);
  webkit_user_content_manager_add_script(content, script);
}

void script_message(WebKitUserContentManager*, WebKitJavascriptResult* result,
                    gpointer data) {
  auto* web = static_cast<OcWeb*>(data);
  JSCValue* value = webkit_javascript_result_get_js_value(result);
  if (!jsc_value_is_string(value)) return;
  g_autofree gchar* json = jsc_value_to_string(value);
  web->events->message(web->ctx, web->area, json, since_press(web));
}

// --- Keys, presses, focus ---------------------------------------------------

// Flutter's logical key id for a GDK key value; 0 when not known.
int64_t logical_key(guint keyval) {
  switch (keyval) {
    case GDK_KEY_Escape:
      return 0x0010000001b;
    case GDK_KEY_Tab:
    case GDK_KEY_ISO_Left_Tab:
      return 0x00100000009;
    case GDK_KEY_Return:
    case GDK_KEY_KP_Enter:
      return 0x0010000000d;
    case GDK_KEY_BackSpace:
      return 0x00100000008;
    case GDK_KEY_Delete:
      return 0x0010000007f;
    case GDK_KEY_Down:
      return 0x00100000301;
    case GDK_KEY_Left:
      return 0x00100000302;
    case GDK_KEY_Right:
      return 0x00100000303;
    case GDK_KEY_Up:
      return 0x00100000304;
    case GDK_KEY_End:
      return 0x00100000305;
    case GDK_KEY_Home:
      return 0x00100000306;
    case GDK_KEY_Page_Down:
      return 0x00100000307;
    case GDK_KEY_Page_Up:
      return 0x00100000308;
    default:
      break;
  }
  if (keyval >= GDK_KEY_F1 && keyval <= GDK_KEY_F12) {
    return 0x00100000801 + (keyval - GDK_KEY_F1);
  }
  gunichar c = gdk_keyval_to_unicode(gdk_keyval_to_lower(keyval));
  return c > 0x20 || c == 0x20 ? static_cast<int64_t>(c) : 0;
}

gboolean key_press(GtkWidget*, GdkEventKey* event, gpointer data) {
  auto* web = static_cast<OcWeb*>(data);
  web->last_press_us = g_get_monotonic_time();
  int64_t key = logical_key(event->keyval);
  if (key == 0) return FALSE;
  guint state = event->state & gtk_accelerator_get_default_mod_mask();
  bool control = state & GDK_CONTROL_MASK;
  bool shift = state & GDK_SHIFT_MASK;
  bool alt = state & GDK_MOD1_MASK;
  bool meta = state & (GDK_META_MASK | GDK_SUPER_MASK);
  for (size_t i = 0; i < web->shortcuts.size(); i++) {
    const OcWebShortcut& s = web->shortcuts[i];
    if (s.key == key && (s.control != 0) == control &&
        (s.shift != 0) == shift && (s.alt != 0) == alt &&
        (s.meta != 0) == meta) {
      // The app's, not the page's.
      web->events->shortcut(web->ctx, web->area, static_cast<int>(i));
      return TRUE;
    }
  }
  return FALSE;
}

gboolean button_press(GtkWidget*, GdkEvent*, gpointer data) {
  static_cast<OcWeb*>(data)->last_press_us = g_get_monotonic_time();
  return FALSE;
}

gboolean focus_in(GtkWidget*, GdkEvent*, gpointer data) {
  auto* web = static_cast<OcWeb*>(data);
  web->events->focus(web->ctx, web->area, 1);
  return FALSE;
}

gboolean focus_out(GtkWidget*, GdkEvent*, gpointer data) {
  auto* web = static_cast<OcWeb*>(data);
  web->events->focus(web->ctx, web->area, 0);
  return FALSE;
}

// Draws the clip and what it holds inside the frame's rounded corners, so what Flutter drew under them stays. GTK restores the context
// after each handler of `draw`, so the widget's own drawing is done here.
gboolean round_corners(GtkWidget* widget, cairo_t* cr, gpointer data) {
  auto* web = static_cast<OcWeb*>(data);
  const double limit = MIN(web->frame.width, web->frame.height) / 2.0;
  const double upper = MIN(web->top_radius, limit);
  const double lower = MIN(web->bottom_radius, limit);
  if (upper <= 0 && lower <= 0) return FALSE;
  const double left = web->frame.x - web->clip_rect.x;
  const double top = web->frame.y - web->clip_rect.y;
  const double right = left + web->frame.width;
  const double bottom = top + web->frame.height;
  cairo_save(cr);
  cairo_new_path(cr);
  // An arc of radius 0 is the square corner itself.
  cairo_arc(cr, left + upper, top + upper, upper, G_PI, 3 * G_PI_2);
  cairo_arc(cr, right - upper, top + upper, upper, 3 * G_PI_2, 2 * G_PI);
  cairo_arc(cr, right - lower, bottom - lower, lower, 0, G_PI_2);
  cairo_arc(cr, left + lower, bottom - lower, lower, G_PI_2, G_PI);
  cairo_close_path(cr);
  cairo_clip(cr);
  GTK_WIDGET_GET_CLASS(widget)->draw(widget, cr);
  cairo_restore(cr);
  return TRUE;
}

gboolean child_position(GtkOverlay*, GtkWidget* widget,
                        GdkRectangle* allocation, gpointer data) {
  auto* web = static_cast<OcWeb*>(data);
  if (widget != web->clip) return FALSE;
  *allocation = web->clip_rect;
  return TRUE;
}

// --- Snapshots ---------------------------------------------------------------

}  // namespace

namespace {

struct Snapshot {
  OcWeb* web;  // Null once the view is gone.
  OcWebSnapshotDone done;
  void* user;
  GCancellable* cancellable;
  guint fallback;
  bool finished;
  int refs;  // The WebKit callback and the fallback timer.
};

void snapshot_unref(Snapshot* shot) {
  if (--shot->refs > 0) return;
  g_object_unref(shot->cancellable);
  delete shot;
}

// Whether the surface is a picture to send: an image of 32-bit pixels that
// aren't all one colour (a GPU-only frame the UI process never saw). An
// RGB24 surface's unused byte becomes opaque alpha, in place.
bool pixels_of(cairo_surface_t* surface) {
  if (surface == nullptr ||
      cairo_surface_status(surface) != CAIRO_STATUS_SUCCESS ||
      cairo_surface_get_type(surface) != CAIRO_SURFACE_TYPE_IMAGE) {
    return false;
  }
  cairo_surface_flush(surface);
  cairo_format_t format = cairo_image_surface_get_format(surface);
  int width = cairo_image_surface_get_width(surface);
  int height = cairo_image_surface_get_height(surface);
  int stride = cairo_image_surface_get_stride(surface);
  unsigned char* data = cairo_image_surface_get_data(surface);
  if ((format != CAIRO_FORMAT_ARGB32 && format != CAIRO_FORMAT_RGB24) ||
      data == nullptr || width <= 0 || height <= 0) {
    return false;
  }
  if (format == CAIRO_FORMAT_RGB24) {
    for (int y = 0; y < height; y++) {
      auto* row = reinterpret_cast<uint32_t*>(data + y * stride);
      for (int x = 0; x < width; x++) row[x] |= 0xff000000u;
    }
    cairo_surface_mark_dirty(surface);
  }
  uint32_t first = *reinterpret_cast<const uint32_t*>(data);
  for (int y = 0; y < height; y++) {
    auto* row = reinterpret_cast<const uint32_t*>(data + y * stride);
    for (int x = 0; x < width; x++) {
      if (row[x] != first) return true;
    }
  }
  return false;
}

void finish_snapshot(Snapshot* shot, cairo_surface_t* surface) {
  if (shot->finished) return;
  shot->finished = true;
  if (shot->fallback != 0) {
    g_source_remove(shot->fallback);
    shot->fallback = 0;
    snapshot_unref(shot);
  }
  g_cancellable_cancel(shot->cancellable);
  if (shot->web != nullptr) {
    auto& list = shot->web->snapshots;
    for (auto it = list.begin(); it != list.end(); ++it) {
      if (*it == shot) {
        list.erase(it);
        break;
      }
    }
  }
  if (!pixels_of(surface)) {
    shot->done(shot->user, nullptr, 0, 0, 0);
    return;
  }
  // The surface's own bytes: the caller keeps it alive through the call.
  shot->done(shot->user, cairo_image_surface_get_data(surface),
             cairo_image_surface_get_width(surface),
             cairo_image_surface_get_height(surface),
             cairo_image_surface_get_stride(surface));
}

void snapshot_ready(GObject* source, GAsyncResult* result, gpointer data) {
  auto* shot = static_cast<Snapshot*>(data);
  g_autoptr(GError) error = nullptr;
  cairo_surface_t* surface = webkit_web_view_get_snapshot_finish(
      WEBKIT_WEB_VIEW(source), result, &error);
  if (surface != nullptr) {
    finish_snapshot(shot, surface);
    cairo_surface_destroy(surface);
  }
  snapshot_unref(shot);
}

gboolean snapshot_fallback(gpointer data) {
  auto* shot = static_cast<Snapshot*>(data);
  shot->fallback = 0;
  cairo_surface_t* surface = nullptr;
  if (shot->web != nullptr) {
    GtkWidget* widget = GTK_WIDGET(shot->web->view);
    int width = gtk_widget_get_allocated_width(widget);
    int height = gtk_widget_get_allocated_height(widget);
    // At the screen's pixels, not the page's, as WebKit draws it.
    int scale = MAX(1, gtk_widget_get_scale_factor(widget));
    if (width > 0 && height > 0) {
      surface = cairo_image_surface_create(CAIRO_FORMAT_ARGB32, width * scale,
                                           height * scale);
      cairo_surface_set_device_scale(surface, scale, scale);
      cairo_t* cr = cairo_create(surface);
      gtk_widget_draw(widget, cr);
      cairo_destroy(cr);
    }
  }
  finish_snapshot(shot, surface);
  if (surface != nullptr) cairo_surface_destroy(surface);
  snapshot_unref(shot);
  return G_SOURCE_REMOVE;
}

// --- Notes --------------------------------------------------------------------

struct Note {
  OcWeb* web;  // Null once the note is answered.
  OcWebNoteDone done;
  void* user;
  GCancellable* cancellable;
  guint guard;
  bool finished;
  int refs;  // The script's callback and the guard.
};

void note_unref(Note* note) {
  if (--note->refs > 0) return;
  g_object_unref(note->cancellable);
  delete note;
}

// `page` is the script's answer, or null. The session state is read now,
// not when the note was asked for: WebKit writes a page's scroll position
// and form text into its history item only as the page goes hidden, which
// the script waits for.
void finish_note(Note* note, const char* page) {
  if (note->finished) return;
  note->finished = true;
  if (note->guard != 0) {
    g_source_remove(note->guard);
    note->guard = 0;
    note_unref(note);
  }
  g_cancellable_cancel(note->cancellable);
  OcWeb* web = note->web;
  note->web = nullptr;
  if (web == nullptr) {
    note->done(note->user, nullptr, 0, nullptr, page);
    return;
  }
  auto& list = web->notes;
  for (auto it = list.begin(); it != list.end(); ++it) {
    if (*it == note) {
      list.erase(it);
      break;
    }
  }
  WebKitWebViewSessionState* session =
      webkit_web_view_get_session_state(web->view);
  g_autoptr(GBytes) state = webkit_web_view_session_state_serialize(session);
  webkit_web_view_session_state_unref(session);
  gsize length = 0;
  const auto* bytes =
      state != nullptr
          ? static_cast<const uint8_t*>(g_bytes_get_data(state, &length))
          : nullptr;
  note->done(note->user, length > 0 ? bytes : nullptr, length,
             webkit_web_view_get_uri(web->view), page);
}

void note_ready(GObject* source, GAsyncResult* result, gpointer data) {
  auto* note = static_cast<Note*>(data);
  g_autoptr(GError) error = nullptr;
  JSCValue* value = webkit_web_view_call_async_javascript_function_finish(
      WEBKIT_WEB_VIEW(source), result, &error);
  g_autofree gchar* page = nullptr;
  if (value != nullptr) {
    if (jsc_value_is_string(value)) page = jsc_value_to_string(value);
    g_object_unref(value);
  }
  // A script that failed gives a note without the page's part at once.
  finish_note(note, page);
  note_unref(note);
}

gboolean note_guard(gpointer data) {
  auto* note = static_cast<Note*>(data);
  note->guard = 0;
  finish_note(note, nullptr);
  note_unref(note);
  return G_SOURCE_REMOVE;
}

// Loads the page from a note's session state: its current item, if that is
// a page of the origin. Otherwise false is returned, for the entry page to
// load; the restored history stays behind it, where `decide_policy` keeps
// the page from going back.
bool restore(OcWeb* web, const uint8_t* bytes, size_t length) {
  if (bytes == nullptr || length == 0) return false;
  g_autoptr(GBytes) data = g_bytes_new(bytes, length);
  WebKitWebViewSessionState* state = webkit_web_view_session_state_new(data);
  if (state == nullptr) return false;
  webkit_web_view_restore_session_state(web->view, state);
  webkit_web_view_session_state_unref(state);
  WebKitBackForwardListItem* item = webkit_back_forward_list_get_current_item(
      webkit_web_view_get_back_forward_list(web->view));
  if (item == nullptr ||
      !under_origin(web, webkit_back_forward_list_item_get_uri(item))) {
    return false;
  }
  webkit_web_view_go_to_back_forward_list_item(web->view, item);
  return true;
}

// --- The table ----------------------------------------------------------------

OcWeb* create(GtkWidget* overlay, int64_t area, const char* storage_dir,
              const char* origin, const char* entry_url,
              const char* init_script, int dev_tools,
              const uint8_t* restore_state, size_t restore_length,
              const OcWebEvents* events, void* ctx, char** error) {
  if (!GTK_IS_OVERLAY(overlay)) {
    *error = g_strdup("the window has no overlay for web areas");
    return nullptr;
  }
  if (g_mkdir_with_parents(storage_dir, 0700) != 0) {
    *error = g_strdup_printf("can't make %s", storage_dir);
    return nullptr;
  }
  auto* web = new OcWeb();
  web->area = area;
  web->storage_dir = storage_dir;
  web->origin = origin;
  web->events = events;
  web->ctx = ctx;
  web->overlay = overlay;
  web->frame = GdkRectangle{0, 0, 1, 1};
  web->clip_rect = web->frame;

  WebKitWebContext* context = context_for(web->storage_dir);
  g_autoptr(WebKitUserContentManager) content = webkit_user_content_manager_new();
  // Connected before the name is registered (WebKit's advice).
  g_signal_connect(content, "script-message-received::opencord",
                   G_CALLBACK(script_message), web);
  webkit_user_content_manager_register_script_message_handler_in_world(
      content, "opencord", kWorld);
  g_autoptr(WebKitUserScript) relay = webkit_user_script_new_for_world(
      kRelay, WEBKIT_USER_CONTENT_INJECT_TOP_FRAME,
      WEBKIT_USER_SCRIPT_INJECT_AT_DOCUMENT_START, kWorld, nullptr, nullptr);
  webkit_user_content_manager_add_script(content, relay);
  add_script(content, kPageHandler, WEBKIT_USER_CONTENT_INJECT_TOP_FRAME);
  // The bridge before anything of the page. In every frame: in a framed
  // document it only takes WebRTC away.
  add_script(content, init_script, WEBKIT_USER_CONTENT_INJECT_ALL_FRAMES);

  g_autoptr(WebKitSettings) settings = webkit_settings_new();
  webkit_settings_set_enable_webrtc(settings, FALSE);
  webkit_settings_set_enable_media_stream(settings, FALSE);
  webkit_settings_set_enable_mediasource(settings, TRUE);
  webkit_settings_set_javascript_can_access_clipboard(settings, FALSE);
  webkit_settings_set_javascript_can_open_windows_automatically(settings,
                                                                FALSE);
  webkit_settings_set_enable_fullscreen(settings, FALSE);
  webkit_settings_set_enable_developer_extras(settings, dev_tools != 0);
  webkit_settings_set_enable_back_forward_navigation_gestures(settings, FALSE);
  webkit_settings_set_enable_javascript_markup(settings, TRUE);
  webkit_settings_set_enable_page_cache(settings, FALSE);
  webkit_settings_set_allow_file_access_from_file_urls(settings, FALSE);
  webkit_settings_set_allow_universal_access_from_file_urls(settings, FALSE);

  web->view = WEBKIT_WEB_VIEW(g_object_new(
      WEBKIT_TYPE_WEB_VIEW, "web-context", context, "settings", settings,
      "user-content-manager", content, nullptr));
  g_object_ref_sink(web->view);
  g_object_set_data(G_OBJECT(web->view), "oc-web", web);
  // DNS prefetching: WebKit has none to turn off since 2.42.

  g_signal_connect(web->view, "decide-policy", G_CALLBACK(decide_policy), web);
  g_signal_connect(web->view, "permission-request",
                   G_CALLBACK(refuse_permission), web);
  g_signal_connect(web->view, "create", G_CALLBACK(no_window), web);
  g_signal_connect(web->view, "enter-fullscreen",
                   G_CALLBACK(refuse_fullscreen), web);
  g_signal_connect(web->view, "script-dialog", G_CALLBACK(script_dialog), web);
  g_signal_connect(web->view, "run-file-chooser",
                   G_CALLBACK(run_file_chooser), web);
  g_signal_connect(web->view, "load-changed", G_CALLBACK(load_changed), web);
  g_signal_connect(web->view, "load-failed", G_CALLBACK(load_failed), web);
  g_signal_connect(web->view, "web-process-terminated",
                   G_CALLBACK(process_gone), web);
  g_signal_connect(web->view, "key-press-event", G_CALLBACK(key_press), web);
  g_signal_connect(web->view, "button-press-event", G_CALLBACK(button_press),
                   web);
  g_signal_connect(web->view, "focus-in-event", G_CALLBACK(focus_in), web);
  g_signal_connect(web->view, "focus-out-event", G_CALLBACK(focus_out), web);
  web->child_position_handler = g_signal_connect(
      overlay, "get-child-position", G_CALLBACK(child_position), web);

  // A GtkLayout has its own window, which clips what it holds.
  web->clip = gtk_layout_new(nullptr, nullptr);
  g_object_ref_sink(web->clip);
  gtk_layout_put(GTK_LAYOUT(web->clip), GTK_WIDGET(web->view), 0, 0);
  g_signal_connect(web->clip, "draw", G_CALLBACK(round_corners), web);
  gtk_widget_set_visible(GTK_WIDGET(web->view), TRUE);
  gtk_overlay_add_overlay(GTK_OVERLAY(overlay), web->clip);
  // Hidden until the first frame.
  gtk_widget_set_visible(web->clip, FALSE);
  if (!restore(web, restore_state, restore_length)) {
    webkit_web_view_load_uri(web->view, entry_url);
  }
  return web;
}

// A hidden or removed widget keeps no keyboard, and GTK passes it to no
// other: hand it to Flutter, the overlay's own child.
void give_back_keys(OcWeb* web) {
  if (!gtk_widget_is_focus(GTK_WIDGET(web->view))) return;
  GtkWidget* flutter = gtk_bin_get_child(GTK_BIN(web->overlay));
  if (flutter != nullptr) gtk_widget_grab_focus(flutter);
}

// Off, the pointer finds nothing here and falls through to Flutter, the
// overlay's own child, and the keyboard goes back to it. An earlier press
// stops counting as one in the page.
void set_interactive(OcWeb* web, bool interactive) {
  if (web->interactive && !interactive) {
    give_back_keys(web);
    web->last_press_us = 0;
  }
  web->interactive = interactive;
  // The overlay keeps a window of its own around each of its children. With
  // no input shape on it, GDK looks past it and all it holds.
  GdkWindow* around = gtk_widget_get_parent_window(web->clip);
  if (around == nullptr || around == gtk_widget_get_window(web->overlay)) {
    return;
  }
  cairo_region_t* none = interactive ? nullptr : cairo_region_create();
  gdk_window_input_shape_combine_region(around, none, 0, 0);
  if (none != nullptr) cairo_region_destroy(none);
}

// Gives a hidden view its frame's size, as the overlay would on showing it.
void lay_out_hidden(OcWeb* web) {
  GtkWidget* view = GTK_WIDGET(web->view);
  GtkAllocation now;
  gtk_widget_get_allocation(view, &now);
  if (now.width == web->frame.width && now.height == web->frame.height) return;
  GtkRequisition minimum;
  gtk_widget_get_preferred_size(view, &minimum, nullptr);
  GtkAllocation size{0, 0, MAX(minimum.width, web->frame.width),
                     MAX(minimum.height, web->frame.height)};
  gtk_widget_size_allocate(view, &size);
}

void set_frame(OcWeb* web, double x, double y, double width, double height,
               double clip_x, double clip_y, double clip_width,
               double clip_height, int visible, double top_radius,
               double bottom_radius, int interactive) {
  web->frame = GdkRectangle{static_cast<int>(x), static_cast<int>(y),
                            MAX(1, static_cast<int>(width)),
                            MAX(1, static_cast<int>(height))};
  GdkRectangle clip{static_cast<int>(clip_x), static_cast<int>(clip_y),
                    static_cast<int>(clip_width),
                    static_cast<int>(clip_height)};
  GdkRectangle shown;
  bool any = gdk_rectangle_intersect(&web->frame, &clip, &shown);
  if (!any) shown = GdkRectangle{web->frame.x, web->frame.y, 1, 1};
  web->clip_rect = shown;
  gtk_widget_set_size_request(GTK_WIDGET(web->view), web->frame.width,
                              web->frame.height);
  gtk_layout_move(GTK_LAYOUT(web->clip), GTK_WIDGET(web->view),
                  web->frame.x - shown.x, web->frame.y - shown.y);
  const bool show = visible != 0 && any;
  if (!show) give_back_keys(web);
  gtk_widget_set_visible(web->clip, show);
  // A hidden view is still laid out at its frame (the overlay allocates
  // only what shows): a page loading before it shows gets its real size,
  // which a map in a frame reads its spot from its address against.
  if (!show) lay_out_hidden(web);
  set_interactive(web, interactive != 0);
  web->top_radius = top_radius;
  web->bottom_radius = bottom_radius;
  gtk_widget_queue_resize(web->overlay);
  gtk_widget_queue_draw(web->overlay);
}

void post(OcWeb* web, const char* json) {
  // `json` is JSON from the app, and JSON is a JavaScript expression.
  g_autofree gchar* script =
      g_strdup_printf("window.__opencordReceive && window.__opencordReceive(%s);", json);
  webkit_web_view_evaluate_javascript(web->view, script, -1, nullptr, nullptr,
                                      nullptr, nullptr, nullptr);
}

void reload(OcWeb* web) { webkit_web_view_reload(web->view); }

void focus(OcWeb* web) { gtk_widget_grab_focus(GTK_WIDGET(web->view)); }

void snapshot(OcWeb* web, OcWebSnapshotDone done, void* user) {
  auto* shot = new Snapshot{web, done, user, g_cancellable_new(), 0, false, 2};
  web->snapshots.push_back(shot);
  if (!web->dialogs.empty()) {
    // The page waits for its own dialog, and its web process can't draw:
    // WebKit's snapshot would only answer after the dialog. The UI
    // process's last frame is the picture, at once (only the fallback,
    // so one reference).
    shot->refs = 1;
    snapshot_fallback(shot);
    return;
  }
  shot->fallback = g_timeout_add(kSnapshotWaitMs, snapshot_fallback, shot);
  webkit_web_view_get_snapshot(web->view, WEBKIT_SNAPSHOT_REGION_VISIBLE,
                               WEBKIT_SNAPSHOT_OPTIONS_NONE, shot->cancellable,
                               snapshot_ready, shot);
}

void take_note(OcWeb* web, const char* script, int wait_ms, OcWebNoteDone done,
               void* user) {
  auto* note = new Note{web, done, user, g_cancellable_new(), 0, false, 2};
  web->notes.push_back(note);
  note->guard = g_timeout_add(
      static_cast<guint>(MAX(0, wait_ms)) + kNoteGraceMs, note_guard, note);
  GVariantDict arguments;
  g_variant_dict_init(&arguments, nullptr);
  g_variant_dict_insert(&arguments, "wait", "i", wait_ms);
  webkit_web_view_call_async_javascript_function(
      web->view, script, -1, g_variant_dict_end(&arguments), kWorld, nullptr,
      note->cancellable, note_ready, note);
}

void set_shortcuts(OcWeb* web, const OcWebShortcut* list, int n) {
  web->shortcuts.assign(list, list + (n > 0 ? n : 0));
}

void destroy(OcWeb* web) {
  for (auto& [id, fetch] : web->fetches) {
    g_source_remove(fetch.timeout);
    end_request(fetch.request, "the area closed");
    g_object_unref(fetch.request);
  }
  web->fetches.clear();
  for (auto& [id, dialog] : web->dialogs) finish_dialog(dialog, false, nullptr);
  web->dialogs.clear();
  for (auto& [id, request] : web->choosers) {
    webkit_file_chooser_request_cancel(request);
    g_object_unref(request);
  }
  web->choosers.clear();
  std::vector<Snapshot*> shots = web->snapshots;
  for (Snapshot* shot : shots) {
    shot->web = nullptr;
    finish_snapshot(shot, nullptr);
  }
  web->snapshots.clear();
  // Answered while the view is still there: its state, without the page's
  // part.
  std::vector<Note*> notes = web->notes;
  for (Note* note : notes) finish_note(note, nullptr);
  web->notes.clear();
  g_signal_handler_disconnect(web->overlay, web->child_position_handler);
  g_signal_handlers_disconnect_by_data(web->view, web);
  g_signal_handlers_disconnect_by_data(web->clip, web);
  WebKitUserContentManager* content =
      webkit_web_view_get_user_content_manager(web->view);
  g_signal_handlers_disconnect_by_data(content, web);
  webkit_user_content_manager_unregister_script_message_handler_in_world(
      content, "opencord", kWorld);
  g_object_set_data(G_OBJECT(web->view), "oc-web", nullptr);
  give_back_keys(web);
  webkit_web_view_try_close(web->view);
  gtk_container_remove(GTK_CONTAINER(web->clip), GTK_WIDGET(web->view));
  gtk_container_remove(GTK_CONTAINER(web->overlay), web->clip);
  g_object_unref(web->clip);
  g_object_unref(web->view);
  release_context(web->storage_dir);
  delete web;
}

const OcWebApi kApi = {
    OC_WEB_ABI_VERSION, create,        set_frame,     post,
    reload,             focus,         snapshot,      take_note,
    set_shortcuts,      answer_fetch,  answer_dialog, answer_files,
    destroy,
};

}  // namespace

extern "C" __attribute__((visibility("default"))) const OcWebApi* oc_web_api(
    void) {
  return &kApi;
}
