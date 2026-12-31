// Pages drawn inside Flutter, and the choice between them and today's
// floating pages (Linux compositor pages plan, Task 4).
//
// The choice is per plugin (storage directory) and sticky: its first page
// picks a kind, `inside` asked and the compositor usable, and the plugin's
// other pages follow it until the last one closes. Two kinds at once would
// put two WebKit processes on one directory. A helper that fails before
// its page drew turns that plugin's pages floating for the rest of the run,
// once nothing runs on the directory any more (its old helper exited), and
// the log and the settings row (`insideStatus`) say why; a page already
// answered comes back floating by itself (`surface`). The exception is a helper ended by SIGTRAP (WebKit's own
// fatal error, its sandbox most likely): the plugin stays in helpers, and
// the page shows why (`loadFailed`). A helper that dies after its page drew
// is as any engine's: `processGone`.
//
// The module (texture_page.h) is loaded on the first `inside` create, or
// by `insideStatus`, never at start: the app starts where it can't load.

#include <dlfcn.h>
#include <gio/gio.h>
#include <gtk/gtk.h>
#include <signal.h>
#ifdef GDK_WINDOWING_WAYLAND
#include <gdk/gdkwayland.h>
#endif

#include <cstring>

#include "plugin_internal.h"

namespace {

constexpr const char* kModule = "libopencord_web_area_pages.so";
constexpr const char* kHelper = "opencord_web_area/opencord_web_helper";
constexpr const char* kLibrary = "libopencord_web_area_webkit.so";

// The settings row's reasons (the plan's "Decisions"), exactly.
constexpr const char* kX11 = "X11 sessions aren't supported yet.";
constexpr const char* kNotBuilt = "this build of Opencord doesn't include it.";
constexpr const char* kNoWebKit = "WebKitGTK isn't installed.";
constexpr const char* kNoCompositor = "the page compositor couldn't start.";
// Why the pages of a plugin that fell back float (float_reason).
constexpr const char* kHelperMissing = "the page helper is missing.";
constexpr const char* kHelperFailed = "the page helper failed.";
// A helper ended by SIGTRAP: g_error(), as WebKitGTK's when it can't start
// its sandbox (bwrap refused a user namespace).
constexpr const char* kNoSandbox =
    "the page's sandbox couldn't start (this system may block unprivileged "
    "user namespaces).";

std::string in_lib(const char* name) {
  g_autofree gchar* path =
      g_build_filename(library_dir().c_str(), name, nullptr);
  return path;
}

// The helper that runs the pages: the bundle's, or a test's.
std::string helper_path() {
  const char* forced = g_getenv("OC_WEB_HELPER_PATH");
  return forced != nullptr && *forced ? forced : in_lib(kHelper);
}

// The module's factory, loaded once; null with why.
oc::TexturePagesNew module_factory(std::string* why) {
  static oc::TexturePagesNew factory = nullptr;
  static std::string failure;
  static bool tried = false;
  if (!tried) {
    tried = true;
    void* handle = dlopen(in_lib(kModule).c_str(), RTLD_NOW | RTLD_LOCAL);
    if (handle == nullptr) {
      const char* error = dlerror();
      failure = error != nullptr ? error : "can't load the page compositor";
    } else {
      factory = reinterpret_cast<oc::TexturePagesNew>(
          dlsym(handle, oc::kTexturePagesNew));
      if (factory == nullptr) failure = "the page compositor doesn't match";
    }
  }
  if (factory == nullptr && why != nullptr) *why = failure;
  return factory;
}

bool is_x11_only() {
  if (g_strcmp0(g_getenv("OC_WEB_FORCE_COMPOSITOR"), "1") == 0) return false;
#ifdef GDK_WINDOWING_WAYLAND
  GdkDisplay* display = gdk_display_get_default();
  return display == nullptr || !GDK_IS_WAYLAND_DISPLAY(display);
#else
  return true;
#endif
}

// --- insideStatus ---------------------------------------------------------------

void finish_status(OpencordWebAreaPlugin* self, bool available,
                   const char* reason) {
  self->status_known = true;
  self->status_asking = false;
  self->status_available = available;
  *self->status_reason = reason != nullptr ? reason : "";
  const char* why = !available                   ? reason
                    : self->float_reason->empty() ? nullptr
                                                  : self->float_reason->c_str();
  std::vector<FlMethodCall*> waiting;
  waiting.swap(*self->status_waiting);
  for (FlMethodCall* call : waiting) {
    FlValue* answer = fl_value_new_map();
    fl_value_set_string_take(answer, "available", fl_value_new_bool(available));
    fl_value_set_string_take(answer, "reason",
                             why == nullptr ? fl_value_new_null()
                                            : fl_value_new_string(why));
    respond_ok(call, answer);
    g_object_unref(call);
  }
}

// Dart keeps its first answer: it is told when the status changes.
void tell_status(OpencordWebAreaPlugin* self, bool available,
                 const char* reason) {
  FlValue* args = fl_value_new_map();
  fl_value_set_string_take(args, "available", fl_value_new_bool(available));
  fl_value_set_string_take(args, "reason", fl_value_new_string(reason));
  tell(self, "insideStatus", args);
}

// The compositor failed to start in this run (ensure_pages): every later
// question gets that.
void compositor_failed(OpencordWebAreaPlugin* self) {
  self->status_known = true;
  self->status_asking = false;
  self->status_available = false;
  *self->status_reason = kNoCompositor;
  tell_status(self, false, kNoCompositor);
}

// A plugin's pages float for the rest of the run, as its helper failed: the
// status says so, but stays available, as other plugins may still go to a
// helper. The reason is one of ours, never the helper's own words.
void plugin_floats(OpencordWebAreaPlugin* self) {
  const std::string helper = helper_path();
  *self->float_reason = g_file_test(helper.c_str(), G_FILE_TEST_IS_EXECUTABLE)
                            ? kHelperFailed
                            : kHelperMissing;
  tell_status(self, true, self->float_reason->c_str());
}

void library_checked(GObject* source, GAsyncResult* result, gpointer data) {
  auto* self = OPENCORD_WEB_AREA_PLUGIN(data);
  g_autofree gchar* out = nullptr;
  g_autoptr(GError) error = nullptr;
  auto* process = G_SUBPROCESS(source);
  bool ok = g_subprocess_communicate_utf8_finish(process, result, &out,
                                                 nullptr, &error) &&
            g_subprocess_get_if_exited(process) &&
            g_subprocess_get_exit_status(process) == 0;
  if (!ok) {
    g_message("opencord web area: pages can't be drawn inside: %s",
              out != nullptr && *out ? g_strstrip(out)
              : error != nullptr     ? error->message
                                     : "the page library didn't load");
  }
  if (self->status_waiting != nullptr) {
    if (self->pages_tried && self->pages == nullptr)
      finish_status(self, false, kNoCompositor);
    else
      finish_status(self, ok, ok ? nullptr : kNoWebKit);
  }
  g_object_unref(self);
}

}  // namespace

void inside_status(OpencordWebAreaPlugin* self, FlMethodCall* call) {
  self->status_waiting->push_back(FL_METHOD_CALL(g_object_ref(call)));
  if (self->pages_tried && self->pages == nullptr) {
    // The compositor failed to start earlier in this run.
    g_message("opencord web area: pages can't be drawn inside: %s",
              self->pages_why->c_str());
    finish_status(self, false, kNoCompositor);
    return;
  }
  if (self->status_known) {
    finish_status(self, self->status_available, self->status_reason->c_str());
    return;
  }
  if (self->status_asking) return;
  self->status_asking = true;
  if (is_x11_only()) {
    finish_status(self, false, kX11);
    return;
  }
#ifndef OC_TEXTURE_PAGES
  finish_status(self, false, kNotBuilt);
  return;
#else
  const std::string helper = in_lib(kHelper);
  if (!g_file_test(in_lib(kModule).c_str(), G_FILE_TEST_EXISTS) ||
      !g_file_test(helper.c_str(), G_FILE_TEST_IS_EXECUTABLE)) {
    finish_status(self, false, kNotBuilt);
    return;
  }
  std::string why;
  if (module_factory(&why) == nullptr) {
    g_message("opencord web area: the page compositor won't load: %s",
              why.c_str());
    finish_status(self, false, kNoCompositor);
    return;
  }
  // Whether WebKitGTK loads, asked of the helper: the app doesn't load it.
  const std::string library = in_lib(kLibrary);
  const char* argv[] = {helper.c_str(), "--check-library", library.c_str(),
                        nullptr};
  g_autoptr(GError) error = nullptr;
  GSubprocess* process = g_subprocess_newv(
      argv, static_cast<GSubprocessFlags>(G_SUBPROCESS_FLAGS_STDOUT_PIPE |
                                          G_SUBPROCESS_FLAGS_STDERR_SILENCE),
      &error);
  if (process == nullptr) {
    g_message("opencord web area: the page helper won't run: %s",
              error->message);
    finish_status(self, false, kNotBuilt);
    return;
  }
  g_subprocess_communicate_utf8_async(process, nullptr, nullptr,
                                      library_checked, g_object_ref(self));
  g_object_unref(process);
#endif
}

// --- The choice -----------------------------------------------------------------

namespace {

void settle(OpencordWebAreaPlugin* self);

void settle_later(OpencordWebAreaPlugin* self) {
  if (self->settle_queued) return;
  self->settle_queued = true;
  g_idle_add_full(
      G_PRIORITY_DEFAULT,
      [](gpointer data) -> gboolean {
        auto* self = OPENCORD_WEB_AREA_PLUGIN(data);
        self->settle_queued = false;
        if (self->areas != nullptr) settle(self);
        return G_SOURCE_REMOVE;
      },
      g_object_ref(self), g_object_unref);
}

Area* find_area(OpencordWebAreaPlugin* self, int64_t area) {
  auto found = self->areas->find(area);
  return found == self->areas->end() ? nullptr : &found->second;
}

// The helper made the page: `create` is answered with its texture.
void on_created(void* data, int64_t area) {
  auto* self = OPENCORD_WEB_AREA_PLUGIN(data);
  Area* a = find_area(self, area);
  if (a == nullptr || a->state != AreaState::kMaking) return;
  a->state = AreaState::kTexture;
  FlValue* made = fl_value_new_map();
  fl_value_set_string_take(made, "surface", fl_value_new_string("texture"));
  fl_value_set_string_take(made, "textureId", fl_value_new_int(a->texture_id));
  respond_ok(a->answer, made);
  g_clear_object(&a->answer);
  // `args` stay: the page comes back floating if its helper fails before
  // it draws.
}

// A helper failed. Before its page drew (made or not), the page is taken
// back from it here, so no process_gone reaches Dart: one ended by SIGTRAP
// (g_error: WebKit's sandbox couldn't start, most likely, which in the app
// would take the app down) shows why and its plugin stays in helpers;
// otherwise the plugin's pages float, this one made again by settle(). A
// page that had drawn goes as with any engine: its process_gone follows,
// and the log says here how the helper ended.
void on_failed(void* data, int64_t area, const char* why, int signal,
               bool drew) {
  auto* self = OPENCORD_WEB_AREA_PLUGIN(data);
  Area* a = find_area(self, area);
  if (a == nullptr) return;
  const bool making = a->state == AreaState::kMaking;
  if (!making && a->state != AreaState::kTexture) return;
  const std::string reason = why != nullptr ? why : "the page helper failed";
  if (!making && drew) {
    // This page had stopped before its helper did: one of the helper's
    // other pages, if any still ran, tells it.
    if (a->stop_told) return;
    tell_stopped(self, a, reason);
    // The helper's other pages end with it: one line for them all.
    for (auto& [other, b] : *self->areas) {
      if (b.dir == a->dir && b.state == AreaState::kTexture) b.stop_told = true;
    }
    return;
  }
  if (signal == SIGTRAP) {
    tell_log(self, "plugin " + plugin_id(*a) + ": its page helper stopped (" +
                       reason + "): " + kNoSandbox);
    // The page is answered, then shows its error state.
    if (making) on_created(data, area);
    a = find_area(self, area);
    if (a == nullptr) return;
  }
  a->table->destroy(a->web);
  self->pages->remove_page(area);
  a->web = nullptr;
  a->table = nullptr;
  if (signal == SIGTRAP) {
    fail_area(self, area, "failed", kNoSandbox);
    return;
  }
  a->state = AreaState::kFellBack;
  a->why = reason;
  settle_later(self);
}

void on_web_process_ended(void* data, int64_t area, int reason) {
  Area* a = find_area(OPENCORD_WEB_AREA_PLUGIN(data), area);
  if (a != nullptr) a->web_process_end = reason;
}

void on_released(void* data, const char*) {
  settle_later(OPENCORD_WEB_AREA_PLUGIN(data));
}

void on_popups(void* data, int64_t area,
               const std::vector<oc::PagePopup>& popups) {
  auto* self = OPENCORD_WEB_AREA_PLUGIN(data);
  if (live_area(self, area) == nullptr) return;
  FlValue* args = fl_value_new_map();
  fl_value_set_string_take(args, "area", fl_value_new_int(area));
  FlValue* list = fl_value_new_list();
  for (const oc::PagePopup& p : popups) {
    FlValue* item = fl_value_new_map();
    fl_value_set_string_take(item, "textureId", fl_value_new_int(p.texture_id));
    fl_value_set_string_take(item, "x", fl_value_new_int(p.x));
    fl_value_set_string_take(item, "y", fl_value_new_int(p.y));
    fl_value_set_string_take(item, "width", fl_value_new_int(p.width));
    fl_value_set_string_take(item, "height", fl_value_new_int(p.height));
    fl_value_append_take(list, item);
  }
  fl_value_set_string_take(args, "popups", list);
  tell(self, "popups", args);
}

void on_view_destroyed(GtkWidget*, gpointer data) {
  stop_inside(OPENCORD_WEB_AREA_PLUGIN(data));
}

// The module, made once; false (with the log saying why) when it can't be.
bool ensure_pages(OpencordWebAreaPlugin* self) {
  if (self->pages_tried) return self->pages != nullptr;
  self->pages_tried = true;
  std::string why;
  oc::TexturePagesNew factory = module_factory(&why);
  FlView* view = fl_plugin_registrar_get_view(self->registrar);
  if (factory != nullptr && view != nullptr) {
    static const oc::TexturePagesHost host = [] {
      oc::TexturePagesHost h;
      h.created = on_created;
      h.failed = on_failed;
      h.web_process_ended = on_web_process_ended;
      h.released = on_released;
      h.popups = on_popups;
      h.keyboard = [](void* data, int64_t area) {
        // The page's view takes the focus in its helper's window.
        Area* a = live_area(OPENCORD_WEB_AREA_PLUGIN(data), area);
        if (a != nullptr && a->state == AreaState::kTexture)
          a->table->focus(a->web);
      };
      h.log = [](void* data, const char* line) {
        tell_log(OPENCORD_WEB_AREA_PLUGIN(data), line);
      };
      return h;
    }();
    oc::TexturePagesHost mine = host;
    mine.data = self;
    const std::string helper = helper_path();
    char* error = nullptr;
    self->pages = factory(
        view, fl_plugin_registrar_get_texture_registrar(self->registrar),
        helper.c_str(), in_lib(kLibrary).c_str(), &mine, &error);
    if (self->pages == nullptr) why = error != nullptr ? error : "?";
    g_free(error);
  } else if (view == nullptr) {
    why = "no Flutter view";
  }
  if (self->pages == nullptr) {
    *self->pages_why = why;
    tell_log(self, std::string("the page compositor couldn't start: ") + why +
                       "; plugin pages float");
    compositor_failed(self);
    return false;
  }
  // Once per run: how frames reach the textures.
  tell_log(self, self->pages->frames_line());
  // The app closes: the helpers get their time to stop.
  g_signal_connect_object(view, "destroy", G_CALLBACK(on_view_destroyed),
                          self, G_CONNECT_DEFAULT);
  return true;
}

// Asks the helper of the area's plugin for its page.
void make_texture(OpencordWebAreaPlugin* self, int64_t area) {
  Area& a = (*self->areas)[area];
  FlValue* args = a.args;
  FlValue* state = lookup(args, "restoreState");
  const bool restoring =
      state != nullptr && fl_value_get_type(state) == FL_VALUE_TYPE_UINT8_LIST;
  const OcWebApi* table = self->pages->api();
  char* error = nullptr;
  OcWeb* web =
      table == nullptr
          ? nullptr
          : table->create(nullptr, area, a.dir.c_str(),
                          string_of(args, "origin"),
                          string_of(args, "entryUrl"),
                          string_of(args, "initScript"), 0,
                          restoring ? fl_value_get_uint8_list(state) : nullptr,
                          restoring ? fl_value_get_length(state) : 0, &kEvents,
                          self, &error);
  if (web == nullptr) {
    a.state = AreaState::kFellBack;
    a.why = error != nullptr ? error : "the page helper is closing";
    g_free(error);
    settle(self);
    return;
  }
  a.web = web;
  a.table = table;
  a.state = AreaState::kMaking;
  a.texture_id = self->pages->add_page(area);
  std::vector<OcWebShortcut> shortcuts = shortcuts_of(args);
  table->set_shortcuts(web, shortcuts.data(),
                       static_cast<int>(shortcuts.size()));
}

// Pages that fell back go floating if nothing else of their plugin is in a
// helper (else they fail: the plugin can't have both kinds); pages waiting
// to float are made once nothing runs on their directory.
void settle(OpencordWebAreaPlugin* self) {
  std::vector<int64_t> fell, waiting;
  for (auto& [area, a] : *self->areas) {
    if (a.state == AreaState::kFellBack) fell.push_back(area);
  }
  for (int64_t area : fell) {
    Area& a = (*self->areas)[area];
    bool others = false;
    for (auto& [other, b] : *self->areas) {
      if (b.dir == a.dir && (b.state == AreaState::kMaking ||
                             b.state == AreaState::kTexture))
        others = true;
    }
    if (others) {
      const std::string why = a.why;
      fail_area(self, area, "failed", why.c_str());
      continue;
    }
    (*self->plugins)[a.dir].texture = false;
    self->fell_back->insert(a.dir);
    tell_log(self, "plugin " + plugin_id(a) +
                       ": its pages float, the page helper failed: " + a.why);
    plugin_floats(self);
    a.state = AreaState::kWaiting;
  }
  for (auto& [area, a] : *self->areas) {
    if (a.state == AreaState::kWaiting) waiting.push_back(area);
  }
  for (int64_t area : waiting) {
    Area* a = find_area(self, area);
    if (a == nullptr || a->state != AreaState::kWaiting) continue;
    // Never an in-app WebKit on a directory a helper still holds.
    if (self->pages != nullptr && self->pages->dir_busy(a->dir)) continue;
    make_floating(self, area);
  }
}

}  // namespace

void create_area(OpencordWebAreaPlugin* self, FlMethodCall* call,
                 FlValue* args) {
  int64_t area = int_of(args, "area", -1);
  if (self->areas->count(area) != 0) {
    respond_error(call, "failed", "that area exists");
    return;
  }
  std::string dir = storage_dir(args);
  if (dir.empty() || string_of(args, "origin") == nullptr ||
      string_of(args, "entryUrl") == nullptr ||
      string_of(args, "initScript") == nullptr) {
    respond_error(call, "failed", "missing arguments");
    return;
  }
  PluginPages& plugin = (*self->plugins)[dir];
  if (plugin.pages == 0) {
    // A plugin whose helper failed before its page drew floats for the run.
    plugin.texture = bool_of(args, "inside") &&
                     self->fell_back->count(dir) == 0 && ensure_pages(self);
  }
  plugin.pages++;
  Area& a = (*self->areas)[area];
  a.dir = dir;
  a.answer = FL_METHOD_CALL(g_object_ref(call));
  a.args = fl_value_ref(args);
  if (plugin.texture) {
    make_texture(self, area);
  } else {
    a.state = AreaState::kWaiting;
    settle(self);
  }
}

void fail_area(OpencordWebAreaPlugin* self, int64_t area, const char* code,
               const char* message) {
  Area& a = (*self->areas)[area];
  if (a.answer != nullptr) {
    respond_error(a.answer, code, message);
    forget_area(self, area);
    return;
  }
  a.state = AreaState::kFailed;
  FlValue* args = fl_value_new_map();
  fl_value_set_string_take(args, "area", fl_value_new_int(area));
  fl_value_set_string_take(args, "message", fl_value_new_string(message));
  tell(self, "loadFailed", args);
}

void forget_area(OpencordWebAreaPlugin* self, int64_t area) {
  auto found = self->areas->find(area);
  if (found == self->areas->end()) return;
  g_clear_object(&found->second.answer);
  g_clear_pointer(&found->second.args, fl_value_unref);
  const std::string dir = found->second.dir;
  self->areas->erase(found);
  auto plugin = self->plugins->find(dir);
  if (plugin != self->plugins->end() && --plugin->second.pages <= 0)
    self->plugins->erase(plugin);
}

void stop_inside(OpencordWebAreaPlugin* self) {
  if (self->pages == nullptr || self->areas == nullptr) return;
  std::vector<int64_t> inside;
  for (auto& [area, a] : *self->areas) {
    if (a.state == AreaState::kTexture || a.state == AreaState::kMaking)
      inside.push_back(area);
  }
  for (int64_t area : inside) end_area(self, area);
  self->pages->quit();
}
