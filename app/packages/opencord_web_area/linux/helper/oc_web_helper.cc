// The page helper (Linux compositor pages plan, Task 3): one process per
// plugin (storage directory). GTK on Wayland only, connected to the app's
// compositor through WAYLAND_SOCKET; the page library
// (libopencord_web_area_webkit.so) loaded with dlopen and run as it is, so
// the page rules exist once. Each page is a GtkWindow (undecorated, app_id
// `opencord-area-<area>`) holding a GtkOverlay, given to the library's
// create as the overlay.
//
// usage: opencord_web_helper --control-fd N --library PATH
//
// It reads the app's calls from its control fd (oc_control.h) and sends the
// library's events back, one message per OcWebApi call or OcWebEvents
// callback, with the same names and arguments. Developer tools are always
// off. It exits 2 when GDK isn't on Wayland, and when the app goes (its
// control channel ends, SIGTERM, or the parent's death signal).

#include <dlfcn.h>
#include <errno.h>
#include <fcntl.h>
#include <gdk/gdkwayland.h>
#include <glib-unix.h>
#include <gtk/gtk.h>
#include <malloc.h>
#include <signal.h>
#include <sys/prctl.h>
#include <sys/resource.h>

#include <cstdio>
#include <cstring>
#include <map>
#include <memory>
#include <string>
#include <vector>

#include "oc_control.h"
#include "oc_web_abi.h"
#include "web_process_end.h"

namespace {

using oc::control::Channel;
using oc::control::Json;

constexpr int64_t kMaxId = int64_t{1} << 53;
constexpr size_t kMaxList = 1024;  // shortcuts, headers, paths
constexpr int kMaxSide = 16384;
// Within the message cap once base64 has made it 4/3 bigger.
constexpr size_t kMaxBytes = oc::control::kMaxReplyBytes;

struct Page {
  int64_t area = 0;
  GtkWidget* window = nullptr;
  OcWeb* web = nullptr;
  bool shown = false;
};

struct Helper {
  const OcWebApi* api = nullptr;
  std::unique_ptr<Channel> channel;
  std::map<int64_t, Page*> pages;
  bool quitting = false;
};

Helper g_helper;

void Send(const Json& message) {
  if (g_helper.channel) g_helper.channel->Send(message);
}

Json Event(const char* name, int64_t area) {
  Json m = Json::Object();
  m.set("name", Json::String(name));
  m.set("area", Json::Int(area));
  return m;
}

// --- The library's events → the app ------------------------------------------

void OnFetch(void*, int64_t area, uint64_t id, const char* url,
             const char* range, int media) {
  Json m = Event("fetch", area);
  m.set("id", Json::Int(static_cast<int64_t>(id)));
  m.set("url", Json::StringOrNull(url));
  m.set("range", Json::StringOrNull(range));
  m.set("media", Json::Bool(media != 0));
  Send(m);
}

void OnLoaded(void*, int64_t area) { Send(Event("loaded", area)); }

void OnLoadFailed(void*, int64_t area, const char* message) {
  Json m = Event("load_failed", area);
  m.set("message", Json::String(message ? message : ""));
  Send(m);
}

void OnProcessGone(void*, int64_t area) {
  Json m = Event("process_gone", area);
  m.set("reason", Json::Int(oc::take_web_process_end()));
  Send(m);
}

void OnNavigationBlocked(void*, int64_t area, const char* url) {
  Json m = Event("navigation_blocked", area);
  m.set("url", Json::String(url ? url : ""));
  Send(m);
}

void OnOpenLink(void*, int64_t area, const char* url, int64_t since_press_ms) {
  Json m = Event("open_link", area);
  m.set("url", Json::String(url ? url : ""));
  m.set("since_press_ms", Json::Int(since_press_ms));
  Send(m);
}

void OnMessage(void*, int64_t area, const char* json, int64_t since_press_ms) {
  Json m = Event("message", area);
  m.set("json", Json::String(json ? json : ""));
  m.set("since_press_ms", Json::Int(since_press_ms));
  Send(m);
}

void OnDialog(void*, int64_t area, uint64_t id, const char* kind,
              const char* message, const char* default_text) {
  Json m = Event("dialog", area);
  m.set("id", Json::Int(static_cast<int64_t>(id)));
  m.set("kind", Json::String(kind ? kind : ""));
  m.set("message", Json::String(message ? message : ""));
  m.set("default_text", Json::StringOrNull(default_text));
  Send(m);
}

void OnChooseFiles(void*, int64_t area, uint64_t id, const char* const* accept,
                   int n_accept, int multiple) {
  Json m = Event("choose_files", area);
  m.set("id", Json::Int(static_cast<int64_t>(id)));
  Json list = Json::Array();
  for (int i = 0; i < n_accept && static_cast<size_t>(i) < kMaxList; i++)
    list.push(Json::String(accept[i] ? accept[i] : ""));
  m.set("accept", std::move(list));
  m.set("multiple", Json::Bool(multiple != 0));
  Send(m);
}

void OnFocus(void*, int64_t area, int focused) {
  Json m = Event("focus", area);
  m.set("focused", Json::Bool(focused != 0));
  Send(m);
}

void OnShortcut(void*, int64_t area, int index) {
  Json m = Event("shortcut", area);
  m.set("index", Json::Int(index));
  Send(m);
}

const OcWebEvents kEvents = {
    OnFetch,     OnLoaded,  OnLoadFailed,  OnProcessGone,
    OnNavigationBlocked,    OnOpenLink,    OnMessage,
    OnDialog,    OnChooseFiles, OnFocus,   OnShortcut,
};

// --- Pages -------------------------------------------------------------------

void DestroyPage(Page* page) {
  g_helper.pages.erase(page->area);
  // The library first, while its overlay is still there.
  if (page->web) g_helper.api->destroy(page->web);
  gtk_widget_destroy(page->window);
  delete page;
}

void Quit() {
  if (g_helper.quitting) return;
  g_helper.quitting = true;
  std::vector<Page*> pages;
  for (auto& [area, page] : g_helper.pages) pages.push_back(page);
  for (Page* page : pages) DestroyPage(page);
  gtk_main_quit();
}

// The compositor closes a window it won't show; the page stays (the app
// decides when it ends).
gboolean OnDelete(GtkWidget*, GdkEvent*, gpointer data) {
  fprintf(stderr, "opencord_web_helper: the compositor closed area %lld\n",
          static_cast<long long>(static_cast<Page*>(data)->area));
  return TRUE;
}

void Create(const Json& m, int64_t area) {
  const std::string *dir, *origin, *entry, *script;
  std::vector<uint8_t> restore;
  bool restoring = false;
  if (!oc::control::GetString(m, "storage_dir", &dir) ||
      !oc::control::GetString(m, "origin", &origin) ||
      !oc::control::GetString(m, "entry_url", &entry) ||
      !oc::control::GetString(m, "init_script", &script) ||
      !oc::control::GetBytes(m, "restore_state", kMaxBytes, &restore,
                             &restoring)) {
    Json failed = Event("create_failed", area);
    failed.set("why", Json::String("bad create arguments"));
    Send(failed);
    return;
  }
  if (g_helper.pages.count(area)) {
    Json failed = Event("create_failed", area);
    failed.set("why", Json::String("that area has a page"));
    Send(failed);
    return;
  }
  auto* page = new Page();
  page->area = area;
  page->window = gtk_window_new(GTK_WINDOW_TOPLEVEL);
  gtk_window_set_decorated(GTK_WINDOW(page->window), FALSE);
  g_signal_connect(page->window, "delete-event", G_CALLBACK(OnDelete), page);
  GtkWidget* overlay = gtk_overlay_new();
  // The overlay's own child, where the library gives the keyboard back.
  GtkWidget* base = gtk_drawing_area_new();
  gtk_widget_set_can_focus(base, TRUE);
  gtk_container_add(GTK_CONTAINER(overlay), base);
  gtk_container_add(GTK_CONTAINER(page->window), overlay);
  gtk_widget_show(base);
  gtk_widget_show(overlay);
  char* error = nullptr;
  page->web = g_helper.api->create(
      overlay, area, dir->c_str(), origin->c_str(), entry->c_str(),
      script->c_str(), /*dev_tools=*/0,
      restoring && !restore.empty() ? restore.data() : nullptr,
      restoring ? restore.size() : 0, &kEvents, nullptr, &error);
  if (page->web == nullptr) {
    Json failed = Event("create_failed", area);
    failed.set("why", Json::String(error ? error : "no view"));
    g_free(error);
    gtk_widget_destroy(page->window);
    delete page;
    Send(failed);
    return;
  }
  oc::watch_web_process_ends();
  g_helper.pages[area] = page;
  Send(Event("created", area));
}

// The page fills its window, which the compositor sizes; position, clip
// and corners belong to the app's texture. The window is shown at the
// first set_frame: the app sizes the area in the compositor before it.
void SetFrame(Page* page, const Json& m) {
  double width = 0, height = 0;
  bool visible = false, interactive = false;
  if (!oc::control::GetNumber(m, "width", &width) ||
      !oc::control::GetNumber(m, "height", &height) ||
      !oc::control::GetBool(m, "visible", &visible) ||
      !oc::control::GetBool(m, "interactive", &interactive))
    return;
  int w = static_cast<int>(CLAMP(width, 1, kMaxSide));
  int h = static_cast<int>(CLAMP(height, 1, kMaxSide));
  if (!page->shown) {
    page->shown = true;
    gtk_window_set_default_size(GTK_WINDOW(page->window), w, h);
    // GTK 3 sends the program name as the toplevel's app_id when it is
    // first shown: the compositor binds the window to its area by it.
    g_autofree gchar* app_id =
        g_strdup_printf("opencord-area-%lld", static_cast<long long>(page->area));
    g_set_prgname(app_id);
    gtk_widget_show(page->window);
  }
  g_helper.api->set_frame(page->web, 0, 0, w, h, 0, 0, w, h, visible ? 1 : 0,
                          0, 0, interactive ? 1 : 0);
}

struct Reply {
  int64_t area;
  int64_t id;
};

void SnapshotDone(void* user, const uint8_t* bgra, int width, int height,
                  int stride) {
  std::unique_ptr<Reply> reply(static_cast<Reply*>(user));
  Json m = Event("snapshot_done", reply->area);
  m.set("id", Json::Int(reply->id));
  Json bare = m;
  bare.set("bgra", Json());
  if (bgra != nullptr && width > 0 && height > 0 && stride >= width * 4 &&
      static_cast<size_t>(stride) * height <= kMaxBytes) {
    m.set("bgra", Json::Bytes(bgra, static_cast<size_t>(stride) * height));
    m.set("width", Json::Int(width));
    m.set("height", Json::Int(height));
    m.set("stride", Json::Int(stride));
  } else {
    m = bare;
  }
  if (g_helper.channel && !g_helper.channel->Send(m)) Send(bare);
}

void NoteDone(void* user, const uint8_t* state, size_t state_length,
              const char* url, const char* page) {
  std::unique_ptr<Reply> reply(static_cast<Reply*>(user));
  Json m = Event("note_done", reply->area);
  m.set("id", Json::Int(reply->id));
  m.set("url", Json::StringOrNull(url));
  m.set("page", Json::StringOrNull(page));
  Json bare = m;
  bare.set("state", Json());
  m.set("state", state_length <= kMaxBytes ? Json::Bytes(state, state_length)
                                           : Json());
  if (g_helper.channel && !g_helper.channel->Send(m)) Send(bare);
}

void SetShortcuts(Page* page, const Json& m) {
  const Json* list = m.get("list");
  if (list == nullptr || list->type() != Json::Type::Array ||
      list->items().size() > kMaxList)
    return;
  std::vector<OcWebShortcut> shortcuts;
  for (const Json& item : list->items()) {
    int64_t key = 0;
    bool control = false, shift = false, alt = false, meta = false;
    if (!oc::control::GetInt(item, "key", INT64_MIN, INT64_MAX, &key) ||
        !oc::control::GetBool(item, "control", &control) ||
        !oc::control::GetBool(item, "shift", &shift) ||
        !oc::control::GetBool(item, "alt", &alt) ||
        !oc::control::GetBool(item, "meta", &meta))
      return;
    shortcuts.push_back(OcWebShortcut{key, control, shift, alt, meta});
  }
  g_helper.api->set_shortcuts(page->web, shortcuts.data(),
                              static_cast<int>(shortcuts.size()));
}

void AnswerFetch(Page* page, const Json& m, int64_t id) {
  int64_t status = 0, offset = -1, length = 0;
  std::vector<std::string> names, values;
  std::vector<uint8_t> body;
  bool has_body = false;
  const std::string* file = nullptr;
  if (!oc::control::GetInt(m, "status", INT32_MIN, INT32_MAX, &status) ||
      !oc::control::GetStrings(m, "names", kMaxList, &names) ||
      !oc::control::GetStrings(m, "values", kMaxList, &values) ||
      names.size() != values.size() ||
      !oc::control::GetBytes(m, "body", oc::control::kMaxFetchBody, &body, &has_body) ||
      !oc::control::GetStringOrNull(m, "file_path", &file) ||
      !oc::control::GetInt(m, "file_offset", INT64_MIN, INT64_MAX, &offset) ||
      !oc::control::GetInt(m, "file_length", INT64_MIN, INT64_MAX, &length)) {
    g_helper.api->answer_fetch(page->web, static_cast<uint64_t>(id), -1,
                               nullptr, nullptr, 0, nullptr, 0, nullptr, -1, 0);
    return;
  }
  std::vector<const char*> name_ptrs, value_ptrs;
  for (size_t i = 0; i < names.size(); i++) {
    name_ptrs.push_back(names[i].c_str());
    value_ptrs.push_back(values[i].c_str());
  }
  g_helper.api->answer_fetch(
      page->web, static_cast<uint64_t>(id), static_cast<int>(status),
      name_ptrs.data(), value_ptrs.data(), static_cast<int>(names.size()),
      has_body ? body.data() : nullptr, has_body ? body.size() : 0,
      file ? file->c_str() : nullptr, offset, length);
}

// --- The app's calls ----------------------------------------------------------

void OnControl(void*, const Json& m) {
  const std::string* name = nullptr;
  int64_t area = 0;
  if (!oc::control::GetString(m, "name", &name) ||
      !oc::control::GetInt(m, "area", INT64_MIN, INT64_MAX, &area))
    return;
  if (*name == "create") {
    Create(m, area);
    return;
  }
  auto found = g_helper.pages.find(area);
  if (found == g_helper.pages.end()) return;
  Page* page = found->second;
  const OcWebApi* api = g_helper.api;
  int64_t id = 0;
  const bool has_id = oc::control::GetInt(m, "id", 1, kMaxId, &id);
  const std::string* text = nullptr;
  if (*name == "set_frame") {
    SetFrame(page, m);
  } else if (*name == "post") {
    if (oc::control::GetString(m, "json", &text))
      api->post(page->web, text->c_str());
  } else if (*name == "reload") {
    api->reload(page->web);
  } else if (*name == "focus") {
    api->focus(page->web);
  } else if (*name == "snapshot" && has_id) {
    api->snapshot(page->web, SnapshotDone, new Reply{area, id});
  } else if (*name == "take_note" && has_id) {
    int64_t wait = 0;
    if (oc::control::GetString(m, "script", &text) &&
        oc::control::GetInt(m, "wait_ms", 0, 600000, &wait))
      api->take_note(page->web, text->c_str(), static_cast<int>(wait),
                     NoteDone, new Reply{area, id});
  } else if (*name == "set_shortcuts") {
    SetShortcuts(page, m);
  } else if (*name == "answer_fetch" && has_id) {
    AnswerFetch(page, m, id);
  } else if (*name == "answer_dialog" && has_id) {
    bool ok = false;
    if (oc::control::GetBool(m, "ok", &ok) &&
        oc::control::GetStringOrNull(m, "text", &text))
      api->answer_dialog(page->web, static_cast<uint64_t>(id), ok ? 1 : 0,
                         text ? text->c_str() : nullptr);
  } else if (*name == "answer_files" && has_id) {
    std::vector<std::string> paths;
    if (oc::control::GetStrings(m, "paths", kMaxList, &paths)) {
      std::vector<const char*> ptrs;
      for (auto& p : paths) ptrs.push_back(p.c_str());
      api->answer_files(page->web, static_cast<uint64_t>(id), ptrs.data(),
                        static_cast<int>(ptrs.size()));
    }
  } else if (*name == "destroy") {
    int64_t area = page->area;
    DestroyPage(page);
    // Nothing more comes for the area: the app counts what does.
    Json destroyed = Json::Object();
    destroyed.set("name", Json::String("destroyed"));
    destroyed.set("area", Json::Int(area));
    g_helper.channel->Send(destroyed);
  }
}

void OnControlClosed(void*, const std::string& why) {
  if (!g_helper.quitting)
    fprintf(stderr, "opencord_web_helper: the app's channel ended: %s\n",
            why.c_str());
  Quit();
}

// What today's page process sets before WebKit starts
// (opencord_web_area_plugin.cc), set here as the helper is that process now.
void SetPageEnvironment() {
  // As in the app: WebKit's DMA-BUF renderer holds up the main loop while
  // the page is paused by its own dialog, and here that would hold up the
  // control channel too. A value the user set is kept.
  g_setenv("WEBKIT_DISABLE_DMABUF_RENDERER", "1", FALSE);
  const char* allowed = g_getenv("WEBKIT_GST_ALLOWED_URI_PROTOCOLS");
  g_autofree gchar* with_ours =
      allowed != nullptr && *allowed != '\0'
          ? g_strconcat(allowed, ",opencord-plugin", nullptr)
          : g_strdup("opencord-plugin");
  g_setenv("WEBKIT_GST_ALLOWED_URI_PROTOCOLS", with_ours, TRUE);
  mallopt(M_MMAP_THRESHOLD, 1 << 20);
  // Developer tools stay off: no remote inspector either.
  g_unsetenv("WEBKIT_INSPECTOR_SERVER");
  g_unsetenv("WEBKIT_INSPECTOR_HTTP_SERVER");
}

int Refuse(const char* why) {
  fprintf(stderr, "opencord_web_helper: %s, refusing to run\n", why);
  return 2;
}

}  // namespace

// `--check-library PATH`: whether the page library loads (WebKitGTK is
// installed and the library matches), without opening any display. Exit 0,
// or 3 with the reason on stdout. The app asks this to fill its settings
// row without loading WebKit into itself.
int CheckLibrary(const char* library) {
  void* handle = dlopen(library, RTLD_LAZY | RTLD_LOCAL);
  if (handle == nullptr) {
    const char* why = dlerror();
    printf("%s\n", why ? why : "can't load the page library");
    return 3;
  }
  auto fn = reinterpret_cast<OcWebApiFn>(dlsym(handle, "oc_web_api"));
  const OcWebApi* api = fn != nullptr ? fn() : nullptr;
  if (api == nullptr || api->version != OC_WEB_ABI_VERSION) {
    printf("the WebKitGTK library doesn't match this helper\n");
    return 3;
  }
  return 0;
}

// No core dumps, from here or from WebKit's processes, which inherit the
// limit: until a dump is handed over the kernel keeps the dying helper's
// files open and its exit unseen, so its pages look frozen meanwhile (about
// 30 s on some systems). 1 and not 0: the kernel ignores a limit of 0 when
// core_pattern pipes dumps to a program, and gives up on the dump at 1
// (fs/coredump.c). The hard limit stays, so a developer can raise the soft
// one again (prlimit --core=unlimited --pid). Failing isn't fatal: a crash
// is then only noticed later.
void LimitCoreDumps() {
  struct rlimit core;
  if (getrlimit(RLIMIT_CORE, &core) == 0) {
    if (core.rlim_max == 0) return;  // no room for 1
    core.rlim_cur = 1;
    if (setrlimit(RLIMIT_CORE, &core) == 0) return;
  }
  fprintf(stderr, "opencord_web_helper: can't limit core dumps: %s\n",
          g_strerror(errno));
}

int main(int argc, char** argv) {
  // Gone with the app, if it dies before it can stop us.
  prctl(PR_SET_PDEATHSIG, SIGKILL);
  LimitCoreDumps();
  if (argc == 3 && strcmp(argv[1], "--check-library") == 0)
    return CheckLibrary(argv[2]);
  int control = -1;
  const char* library = nullptr;
  for (int i = 1; i + 1 < argc; i += 2) {
    if (strcmp(argv[i], "--control-fd") == 0)
      control = atoi(argv[i + 1]);
    else if (strcmp(argv[i], "--library") == 0)
      library = argv[i + 1];
  }
  if (control < 3 || library == nullptr) {
    fprintf(stderr, "usage: %s --control-fd N --library PATH\n", argv[0]);
    return 64;
  }
  // The control socket stays ours: WebKit's web and network processes,
  // started from here, never inherit it.
  int fd_flags = fcntl(control, F_GETFD);
  if (fd_flags < 0 || fcntl(control, F_SETFD, fd_flags | FD_CLOEXEC) != 0) {
    fprintf(stderr, "opencord_web_helper: --control-fd %d isn't open\n", control);
    return 64;
  }
  // Wayland only, and only the app's connection: never the desktop's.
  if (g_strcmp0(g_getenv("GDK_BACKEND"), "wayland") != 0)
    return Refuse("not on Wayland (GDK_BACKEND isn't wayland)");
  if (g_getenv("WAYLAND_SOCKET") == nullptr)
    return Refuse("not on Wayland (no WAYLAND_SOCKET)");
  g_unsetenv("DISPLAY");
  SetPageEnvironment();
  // What the system calls the page's sound (a volume mixer): WebKit hands it
  // to its web processes. Not the program name, which is the windows' app_id
  // (SetFrame).
  g_set_application_name("Opencord");
  if (!gtk_init_check(nullptr, nullptr))
    return Refuse("not on Wayland (no connection to the compositor)");
  if (!GDK_IS_WAYLAND_DISPLAY(gdk_display_get_default()))
    return Refuse("not on Wayland (GDK chose another backend)");

  Channel::Handlers handlers;
  handlers.message = OnControl;
  handlers.closed = OnControlClosed;
  // The app's fetch answers are the biggest messages: kMaxFetchBody, as
  // base64, in kMaxAppMessage.
  oc::control::ChannelLimits limits;
  limits.max_message = oc::control::kMaxAppMessage;
  g_helper.channel = std::make_unique<Channel>(control, handlers, limits);

  void* handle = dlopen(library, RTLD_NOW | RTLD_LOCAL);
  const char* why = nullptr;
  if (handle == nullptr) {
    why = dlerror();
  } else {
    auto fn = reinterpret_cast<OcWebApiFn>(dlsym(handle, "oc_web_api"));
    const OcWebApi* api = fn != nullptr ? fn() : nullptr;
    if (api == nullptr || api->version != OC_WEB_ABI_VERSION)
      why = "the WebKitGTK library doesn't match this helper";
    else
      g_helper.api = api;
  }
  if (g_helper.api == nullptr) {
    Json failed = Json::Object();
    failed.set("name", Json::String("failed"));
    failed.set("why", Json::String(why ? why : "can't load the page library"));
    g_helper.channel->Send(failed);
    // The app ends us when it reads it; the queue is flushed meanwhile.
    gtk_main();
    return 1;
  }
  Json ready = Json::Object();
  ready.set("name", Json::String("ready"));
  g_helper.channel->Send(ready);
  g_unix_signal_add(SIGTERM, [](gpointer) -> gboolean {
    Quit();
    return G_SOURCE_REMOVE;
  }, nullptr);
  gtk_main();
  g_helper.channel.reset();
  return 0;
}
