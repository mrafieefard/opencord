// The `opencord/web_area` channel on Linux (web apps plan Task 5): the
// protocol of lib/src/channel_platform.dart over the WebKitGTK library,
// which is loaded on the first `create` and never linked, so the app
// starts without WebKitGTK and its areas report `webkit_missing`.
//
// `areas` (area id → page) loses an entry on `dispose`, and with the
// plugin. Native → Dart calls for an area that's gone are dropped, and so
// are Dart's answers for one. Each page is driven through its own table:
// the in-app library's (a floating view) or the helpers' (a page drawn
// inside Flutter, plugin_inside.cc), so every handler below serves both.

#include "plugin_internal.h"

#include <dlfcn.h>
#include <malloc.h>
#include <flutter_linux/flutter_linux.h>
#include <gtk/gtk.h>
#include <glib/gstdio.h>
#include <sys/stat.h>

#include <cstring>
#include <map>
#include <string>
#include <vector>

#include "oc_web_abi.h"

namespace {

constexpr const char* kChannel = "opencord/web_area";
constexpr const char* kLibrary = "libopencord_web_area_webkit.so";

}  // namespace

G_DEFINE_TYPE(OpencordWebAreaPlugin, opencord_web_area_plugin, g_object_get_type())

namespace {

// The library's table, loaded once; null when it can't be (with why).
const OcWebApi* api(std::string* why) {
  static const OcWebApi* table = nullptr;
  static std::string failure;
  static bool tried = false;
  if (!tried) {
    tried = true;
    // Beside this plugin's own library (the bundle's lib/).
    Dl_info info;
    std::string path = kLibrary;
    if (dladdr(reinterpret_cast<void*>(&api), &info) != 0 &&
        info.dli_fname != nullptr) {
      g_autofree gchar* dir = g_path_get_dirname(info.dli_fname);
      g_autofree gchar* full = g_build_filename(dir, kLibrary, nullptr);
      path = full;
    }
    // WebKit's DMA-BUF renderer keeps the page's frames where
    // gtk_widget_draw can't reach them (a covered area's picture came out
    // blank), and while the page is paused by its own dialog it holds up
    // the main loop (the snapshot's fallback ran 846 ms late). The shared
    // memory renderer has neither problem. Set before WebKit starts; a
    // value the user set is kept.
    g_setenv("WEBKIT_DISABLE_DMABUF_RENDERER", "1", FALSE);
    // WebKit's player refuses schemes it doesn't know; ours is added to the
    // list, for the media extension's source (media/oc_media.cc).
    const char* allowed = g_getenv("WEBKIT_GST_ALLOWED_URI_PROTOCOLS");
    g_autofree gchar* with_ours =
        allowed != nullptr && *allowed != '\0'
            ? g_strconcat(allowed, ",opencord-plugin", nullptr)
            : g_strdup("opencord-plugin");
    g_setenv("WEBKIT_GST_ALLOWED_URI_PROTOCOLS", with_ours, TRUE);
    // A page reads a big file in pieces of up to 8 MB, each a block here
    // and in WebKit. glibc raises its mmap threshold to the largest block
    // freed, after which such blocks come from its arenas, which it keeps:
    // 85 MB after a page read 600 MB in pieces, 23 MB with the threshold
    // fixed. 1 MB keeps every piece its own mapping, given back when freed.
    mallopt(M_MMAP_THRESHOLD, 1 << 20);
    void* handle = dlopen(path.c_str(), RTLD_NOW | RTLD_LOCAL);
    if (handle == nullptr) {
      const char* error = dlerror();
      failure = error != nullptr ? error : "can't load the WebKitGTK library";
    } else {
      auto fn = reinterpret_cast<OcWebApiFn>(dlsym(handle, "oc_web_api"));
      const OcWebApi* candidate = fn != nullptr ? fn() : nullptr;
      if (candidate == nullptr || candidate->version != OC_WEB_ABI_VERSION) {
        failure = "the WebKitGTK library doesn't match this app";
      } else {
        table = candidate;
      }
    }
  }
  if (table == nullptr && why != nullptr) *why = failure;
  return table;
}

}  // namespace

std::string library_dir() {
  Dl_info info;
  if (dladdr(reinterpret_cast<void*>(&library_dir), &info) != 0 &&
      info.dli_fname != nullptr) {
    g_autofree gchar* dir = g_path_get_dirname(info.dli_fname);
    return dir;
  }
  return ".";
}

FlValue* lookup(FlValue* map, const char* key) {
  if (map == nullptr || fl_value_get_type(map) != FL_VALUE_TYPE_MAP) {
    return nullptr;
  }
  return fl_value_lookup_string(map, key);
}

int64_t int_of(FlValue* map, const char* key, int64_t otherwise) {
  FlValue* value = lookup(map, key);
  if (value == nullptr) return otherwise;
  switch (fl_value_get_type(value)) {
    case FL_VALUE_TYPE_INT:
      return fl_value_get_int(value);
    case FL_VALUE_TYPE_FLOAT:
      return static_cast<int64_t>(fl_value_get_float(value));
    default:
      return otherwise;
  }
}

double double_of(FlValue* map, const char* key) {
  FlValue* value = lookup(map, key);
  if (value == nullptr) return 0;
  switch (fl_value_get_type(value)) {
    case FL_VALUE_TYPE_INT:
      return static_cast<double>(fl_value_get_int(value));
    case FL_VALUE_TYPE_FLOAT:
      return fl_value_get_float(value);
    default:
      return 0;
  }
}

const char* string_of(FlValue* map, const char* key) {
  FlValue* value = lookup(map, key);
  if (value == nullptr || fl_value_get_type(value) != FL_VALUE_TYPE_STRING) {
    return nullptr;
  }
  return fl_value_get_string(value);
}

bool bool_of(FlValue* map, const char* key) {
  FlValue* value = lookup(map, key);
  return value != nullptr && fl_value_get_type(value) == FL_VALUE_TYPE_BOOL &&
         fl_value_get_bool(value);
}

std::vector<OcWebShortcut> shortcuts_of(FlValue* map) {
  std::vector<OcWebShortcut> list;
  FlValue* given = lookup(map, "shortcuts");
  if (given == nullptr || fl_value_get_type(given) != FL_VALUE_TYPE_LIST) {
    return list;
  }
  for (size_t i = 0; i < fl_value_get_length(given); i++) {
    FlValue* item = fl_value_get_list_value(given, i);
    list.push_back(OcWebShortcut{int_of(item, "key"), bool_of(item, "control"),
                                 bool_of(item, "shift"), bool_of(item, "alt"),
                                 bool_of(item, "meta")});
  }
  return list;
}

std::string storage_dir(FlValue* args) {
  const char* root = string_of(args, "storageRoot");
  const char* id = string_of(args, "storageId");
  if (root == nullptr || id == nullptr || id[0] == '\0' ||
      strchr(id, '/') != nullptr || strcmp(id, ".") == 0 ||
      strcmp(id, "..") == 0) {
    return std::string();
  }
  g_autofree gchar* dir = g_build_filename(root, id, nullptr);
  return dir;
}

namespace {

int64_t folder_size(const char* path) {
  struct stat info;
  if (lstat(path, &info) != 0) return 0;
  if (S_ISLNK(info.st_mode)) return 0;
  if (!S_ISDIR(info.st_mode)) return info.st_size;
  int64_t total = 0;
  GDir* dir = g_dir_open(path, 0, nullptr);
  if (dir == nullptr) return 0;
  const gchar* name;
  while ((name = g_dir_read_name(dir)) != nullptr) {
    g_autofree gchar* child = g_build_filename(path, name, nullptr);
    total += folder_size(child);
  }
  g_dir_close(dir);
  return total;
}

void remove_tree(const char* path) {
  struct stat info;
  if (lstat(path, &info) != 0) return;
  if (S_ISDIR(info.st_mode) && !S_ISLNK(info.st_mode)) {
    GDir* dir = g_dir_open(path, 0, nullptr);
    if (dir != nullptr) {
      const gchar* name;
      while ((name = g_dir_read_name(dir)) != nullptr) {
        g_autofree gchar* child = g_build_filename(path, name, nullptr);
        remove_tree(child);
      }
      g_dir_close(dir);
    }
    g_rmdir(path);
  } else {
    g_unlink(path);
  }
}

// --- Native → Dart -----------------------------------------------------------

OpencordWebAreaPlugin* plugin_of(void* ctx) {
  return OPENCORD_WEB_AREA_PLUGIN(ctx);
}

}  // namespace

Area* live_area(OpencordWebAreaPlugin* self, int64_t area) {
  if (self->areas == nullptr) return nullptr;
  auto found = self->areas->find(area);
  if (found == self->areas->end()) return nullptr;
  Area& a = found->second;
  const bool live =
      a.state == AreaState::kFloating || a.state == AreaState::kTexture;
  return live && a.web != nullptr ? &a : nullptr;
}

namespace {

FlValue* area_map(int64_t area) {
  FlValue* map = fl_value_new_map();
  fl_value_set_string_take(map, "area", fl_value_new_int(area));
  return map;
}

void set_press(FlValue* map, int64_t since_press_ms) {
  fl_value_set_string_take(map, "sincePressMs",
                           since_press_ms < 0
                               ? fl_value_new_null()
                               : fl_value_new_int(since_press_ms));
}

}  // namespace

void tell(OpencordWebAreaPlugin* self, const char* method, FlValue* args) {
  fl_method_channel_invoke_method(self->channel, method, args, nullptr,
                                  nullptr, nullptr);
  fl_value_unref(args);
}

void tell_log(OpencordWebAreaPlugin* self, const std::string& text) {
  // A reason may hold a helper's words: they stay inside this line.
  std::string line = text;
  for (char& c : line) {
    if (static_cast<unsigned char>(c) < 0x20 || c == 0x7f) c = ' ';
  }
  g_message("opencord web area: %s", line.c_str());
  FlValue* args = fl_value_new_map();
  fl_value_set_string_take(args, "message", fl_value_new_string(line.c_str()));
  tell(self, "log", args);
}

std::string plugin_id(const Area& a) {
  g_autofree gchar* id = g_path_get_basename(a.dir.c_str());
  return id;
}

void tell_stopped(OpencordWebAreaPlugin* self, Area* a,
                  const std::string& why) {
  if (a->stop_told) return;
  a->stop_told = true;
  tell_log(self, "plugin " + plugin_id(*a) + ": its page stopped: " + why);
}

namespace {

// A call whose answer goes back to the view.
struct Asked {
  OpencordWebAreaPlugin* self;
  int64_t area;
  uint64_t id;
};

FlValue* answer_of(GObject* source, GAsyncResult* result) {
  g_autoptr(GError) error = nullptr;
  g_autoptr(FlMethodResponse) response = fl_method_channel_invoke_method_finish(
      FL_METHOD_CHANNEL(source), result, &error);
  if (response == nullptr) return nullptr;
  FlValue* value = fl_method_response_get_result(response, nullptr);
  return value != nullptr ? fl_value_ref(value) : nullptr;
}

void on_fetch(void* ctx, int64_t area, uint64_t id, const char* url,
              const char* range, int media) {
  auto* self = plugin_of(ctx);
  FlValue* args = area_map(area);
  fl_value_set_string_take(args, "url", fl_value_new_string(url));
  if (range != nullptr) {
    fl_value_set_string_take(args, "range", fl_value_new_string(range));
  }
  if (media != 0) {
    fl_value_set_string_take(args, "media", fl_value_new_bool(TRUE));
  }
  auto* asked = new Asked{self, area, id};
  fl_method_channel_invoke_method(
      self->channel, "fetch", args, nullptr,
      [](GObject* source, GAsyncResult* result, gpointer data) {
        auto* asked = static_cast<Asked*>(data);
        g_autoptr(FlValue) answer = answer_of(source, result);
        Area* live = live_area(asked->self, asked->area);
        if (live != nullptr) {
          OcWeb* web = live->web;
          const OcWebApi* table = live->table;
          if (answer == nullptr ||
              fl_value_get_type(answer) != FL_VALUE_TYPE_MAP) {
            table->answer_fetch(web, asked->id, -1, nullptr, nullptr, 0,
                                nullptr, 0, nullptr, -1, 0);
          } else {
            std::vector<std::string> names, values;
            FlValue* headers = lookup(answer, "headers");
            if (headers != nullptr &&
                fl_value_get_type(headers) == FL_VALUE_TYPE_MAP) {
              for (size_t i = 0; i < fl_value_get_length(headers); i++) {
                FlValue* key = fl_value_get_map_key(headers, i);
                FlValue* value = fl_value_get_map_value(headers, i);
                if (fl_value_get_type(key) == FL_VALUE_TYPE_STRING &&
                    fl_value_get_type(value) == FL_VALUE_TYPE_STRING) {
                  names.push_back(fl_value_get_string(key));
                  values.push_back(fl_value_get_string(value));
                }
              }
            }
            std::vector<const char*> name_ptrs, value_ptrs;
            for (size_t i = 0; i < names.size(); i++) {
              name_ptrs.push_back(names[i].c_str());
              value_ptrs.push_back(values[i].c_str());
            }
            FlValue* body = lookup(answer, "body");
            const uint8_t* bytes = nullptr;
            size_t length = 0;
            if (body != nullptr &&
                fl_value_get_type(body) == FL_VALUE_TYPE_UINT8_LIST) {
              bytes = fl_value_get_uint8_list(body);
              length = fl_value_get_length(body);
            }
            table->answer_fetch(
                web, asked->id, static_cast<int>(int_of(answer, "status", 500)),
                name_ptrs.data(), value_ptrs.data(),
                static_cast<int>(names.size()), bytes, length,
                string_of(answer, "file"), int_of(answer, "offset", -1),
                int_of(answer, "length", 0));
          }
        }
        delete asked;
      },
      asked);
  fl_value_unref(args);
}

void on_loaded(void* ctx, int64_t area) {
  tell(plugin_of(ctx), "loaded", area_map(area));
}

void on_load_failed(void* ctx, int64_t area, const char* message) {
  FlValue* args = area_map(area);
  fl_value_set_string_take(args, "message", fl_value_new_string(message));
  tell(plugin_of(ctx), "loadFailed", args);
}

// The page's web process ended, or its helper did (on_failed has told that).
void on_process_gone(void* ctx, int64_t area) {
  auto* self = plugin_of(ctx);
  Area* a = live_area(self, area);
  if (a != nullptr) {
    const int reason = a->state == AreaState::kFloating
                           ? oc::take_web_process_end()
                           : a->web_process_end;
    tell_stopped(self, a,
                 reason == oc::kWebProcessCrashed
                     ? "the page's web process crashed"
                 : reason == oc::kWebProcessOverMemory
                     ? "the page's web process used too much memory"
                     : "the page's web process ended");
  }
  tell(plugin_of(ctx), "processGone", area_map(area));
}

void on_navigation_blocked(void* ctx, int64_t area, const char* url) {
  FlValue* args = area_map(area);
  fl_value_set_string_take(args, "url", fl_value_new_string(url));
  tell(plugin_of(ctx), "navigationBlocked", args);
}

void on_open_link(void* ctx, int64_t area, const char* url,
                  int64_t since_press_ms) {
  FlValue* args = area_map(area);
  fl_value_set_string_take(args, "url", fl_value_new_string(url));
  set_press(args, since_press_ms);
  tell(plugin_of(ctx), "openLink", args);
}

void on_message(void* ctx, int64_t area, const char* json,
                int64_t since_press_ms) {
  FlValue* args = area_map(area);
  fl_value_set_string_take(args, "json", fl_value_new_string(json));
  set_press(args, since_press_ms);
  tell(plugin_of(ctx), "message", args);
}

void on_dialog(void* ctx, int64_t area, uint64_t id, const char* kind,
               const char* message, const char* default_text) {
  auto* self = plugin_of(ctx);
  FlValue* args = area_map(area);
  fl_value_set_string_take(args, "kind", fl_value_new_string(kind));
  fl_value_set_string_take(args, "message",
                           fl_value_new_string(message ? message : ""));
  fl_value_set_string_take(args, "defaultText",
                           default_text != nullptr
                               ? fl_value_new_string(default_text)
                               : fl_value_new_null());
  auto* asked = new Asked{self, area, id};
  fl_method_channel_invoke_method(
      self->channel, "dialog", args, nullptr,
      [](GObject* source, GAsyncResult* result, gpointer data) {
        auto* asked = static_cast<Asked*>(data);
        g_autoptr(FlValue) answer = answer_of(source, result);
        Area* live = live_area(asked->self, asked->area);
        if (live != nullptr) {
          live->table->answer_dialog(live->web, asked->id,
                                      bool_of(answer, "ok") ? 1 : 0,
                                      string_of(answer, "text"));
        }
        delete asked;
      },
      asked);
  fl_value_unref(args);
}

void on_choose_files(void* ctx, int64_t area, uint64_t id,
                     const char* const* accept, int n_accept, int multiple) {
  auto* self = plugin_of(ctx);
  FlValue* args = area_map(area);
  FlValue* list = fl_value_new_list();
  for (int i = 0; i < n_accept; i++) {
    fl_value_append_take(list, fl_value_new_string(accept[i]));
  }
  fl_value_set_string_take(args, "accept", list);
  fl_value_set_string_take(args, "multiple", fl_value_new_bool(multiple != 0));
  auto* asked = new Asked{self, area, id};
  fl_method_channel_invoke_method(
      self->channel, "chooseFiles", args, nullptr,
      [](GObject* source, GAsyncResult* result, gpointer data) {
        auto* asked = static_cast<Asked*>(data);
        g_autoptr(FlValue) answer = answer_of(source, result);
        Area* live = live_area(asked->self, asked->area);
        if (live != nullptr) {
          std::vector<const char*> paths;
          FlValue* given = lookup(answer, "paths");
          if (given != nullptr &&
              fl_value_get_type(given) == FL_VALUE_TYPE_LIST) {
            for (size_t i = 0; i < fl_value_get_length(given); i++) {
              FlValue* path = fl_value_get_list_value(given, i);
              if (fl_value_get_type(path) == FL_VALUE_TYPE_STRING) {
                paths.push_back(fl_value_get_string(path));
              }
            }
          }
          live->table->answer_files(live->web, asked->id, paths.data(),
                                     static_cast<int>(paths.size()));
        }
        delete asked;
      },
      asked);
  fl_value_unref(args);
}

void on_focus(void* ctx, int64_t area, int focused) {
  FlValue* args = area_map(area);
  fl_value_set_string_take(args, "focused", fl_value_new_bool(focused != 0));
  tell(plugin_of(ctx), "focus", args);
}

void on_shortcut(void* ctx, int64_t area, int index) {
  FlValue* args = area_map(area);
  fl_value_set_string_take(args, "index", fl_value_new_int(index));
  tell(plugin_of(ctx), "shortcut", args);
}

}  // namespace

const OcWebEvents kEvents = {
    on_fetch,   on_loaded,     on_load_failed,  on_process_gone,
    on_navigation_blocked,     on_open_link,    on_message,
    on_dialog,  on_choose_files, on_focus,      on_shortcut,
};

namespace {

// --- Dart → native -------------------------------------------------------------

GtkWidget* overlay_of(OpencordWebAreaPlugin* self) {
  FlView* view = fl_plugin_registrar_get_view(self->registrar);
  if (view == nullptr) return nullptr;
  GtkWidget* parent = gtk_widget_get_parent(GTK_WIDGET(view));
  return GTK_IS_OVERLAY(parent) ? parent : nullptr;
}

}  // namespace

void respond_error(FlMethodCall* call, const char* code, const char* message) {
  // Why a page can't open shows in the app's log; a call for an area that
  // has just gone is routine.
  if (strcmp(code, "no_area") != 0) {
    g_warning("opencord web area: %s: %s", code, message);
  }
  fl_method_call_respond_error(call, code, message, nullptr, nullptr);
}

void respond_ok(FlMethodCall* call, FlValue* value) {
  g_autoptr(FlValue) owned = value != nullptr ? value : fl_value_new_null();
  fl_method_call_respond_success(call, owned, nullptr);
}

void make_floating(OpencordWebAreaPlugin* self, int64_t area) {
  Area& a = (*self->areas)[area];
  FlValue* args = a.args;
  std::string why;
  const OcWebApi* table = api(&why);
  if (table == nullptr) {
    fail_area(self, area, "webkit_missing", why.c_str());
    return;
  }
  GtkWidget* overlay = overlay_of(self);
  if (overlay == nullptr) {
    fail_area(self, area, "failed", "the window has no overlay");
    return;
  }
  // A note to load the page from: WebKit's session state, as noted.
  FlValue* state = lookup(args, "restoreState");
  const bool restoring =
      state != nullptr && fl_value_get_type(state) == FL_VALUE_TYPE_UINT8_LIST;
  char* error = nullptr;
  OcWeb* web = table->create(
      overlay, area, a.dir.c_str(), string_of(args, "origin"),
      string_of(args, "entryUrl"), string_of(args, "initScript"),
      bool_of(args, "devTools") ? 1 : 0,
      restoring ? fl_value_get_uint8_list(state) : nullptr,
      restoring ? fl_value_get_length(state) : 0, &kEvents, self, &error);
  if (web == nullptr) {
    fail_area(self, area, "failed", error != nullptr ? error : "no view");
    g_free(error);
    return;
  }
  oc::watch_web_process_ends();
  a.state = AreaState::kFloating;
  a.stop_told = false;
  a.web = web;
  a.table = table;
  std::vector<OcWebShortcut> shortcuts = shortcuts_of(args);
  table->set_shortcuts(web, shortcuts.data(),
                       static_cast<int>(shortcuts.size()));
  if (a.answer != nullptr) {
    respond_ok(a.answer);
    g_clear_object(&a.answer);
  } else {
    // Answered as a texture before: Dart places it as a floating view now.
    FlValue* surface = area_map(area);
    fl_value_set_string_take(surface, "surface",
                             fl_value_new_string("floating"));
    tell(self, "surface", surface);
  }
  g_clear_pointer(&a.args, fl_value_unref);
}

void end_area(OpencordWebAreaPlugin* self, int64_t area) {
  auto found = self->areas->find(area);
  if (found == self->areas->end()) return;
  Area& a = found->second;
  if (a.web != nullptr && a.table != nullptr) a.table->destroy(a.web);
  a.web = nullptr;
  if ((a.state == AreaState::kTexture || a.state == AreaState::kMaking) &&
      self->pages != nullptr)
    self->pages->remove_page(area);
  // A page still being made: its `create` is answered now.
  if (a.answer != nullptr) respond_error(a.answer, "failed", "closed");
  forget_area(self, area);
}

namespace {

void method_call(FlMethodChannel*, FlMethodCall* call, gpointer data) {
  auto* self = OPENCORD_WEB_AREA_PLUGIN(data);
  const gchar* method = fl_method_call_get_name(call);
  FlValue* args = fl_method_call_get_args(call);
  if (strcmp(method, "create") == 0) {
    create_area(self, call, args);
    return;
  }
  if (strcmp(method, "insideStatus") == 0) {
    inside_status(self, call);
    return;
  }
  if (strcmp(method, "storageSize") == 0) {
    std::string dir = storage_dir(args);
    if (dir.empty()) {
      respond_error(call, "failed", "bad storage id");
      return;
    }
    respond_ok(call, fl_value_new_int(folder_size(dir.c_str())));
    return;
  }
  if (strcmp(method, "clearStorage") == 0) {
    std::string dir = storage_dir(args);
    if (dir.empty()) {
      respond_error(call, "failed", "bad storage id");
      return;
    }
    remove_tree(dir.c_str());
    respond_ok(call);
    return;
  }
  const int64_t area = int_of(args, "area", -1);
  if (strcmp(method, "dispose") == 0) {
    end_area(self, area);
    respond_ok(call);
    return;
  }
  Area* live = live_area(self, area);
  if (live == nullptr) {
    respond_error(call, "no_area", method);
    return;
  }
  OcWeb* web = live->web;
  const OcWebApi* table = live->table;
  const bool texture = live->state == AreaState::kTexture;
  if (strcmp(method, "setFrame") == 0) {
    // The clip is optional: without it the whole frame shows.
    double x = double_of(args, "x"), y = double_of(args, "y");
    double width = double_of(args, "width"), height = double_of(args, "height");
    FlValue* clip_width = lookup(args, "clipWidth");
    bool clipped = clip_width != nullptr &&
                   fl_value_get_type(clip_width) != FL_VALUE_TYPE_NULL;
    // A page inside Flutter is sized in its compositor first: the helper
    // shows it at this set_frame.
    if (texture)
      self->pages->place(area, width, height, bool_of(args, "visible"),
                         bool_of(args, "interactive"));
    table->set_frame(web, x, y, width, height,
                     clipped ? double_of(args, "clipX") : x,
                     clipped ? double_of(args, "clipY") : y,
                     clipped ? double_of(args, "clipWidth") : width,
                     clipped ? double_of(args, "clipHeight") : height,
                     bool_of(args, "visible") ? 1 : 0,
                     double_of(args, "topRadius"),
                     double_of(args, "bottomRadius"),
                     bool_of(args, "interactive") ? 1 : 0);
    respond_ok(call);
  } else if (strcmp(method, "pointer") == 0) {
    // Only a texture's page gets the app's pointer events.
    if (texture) {
      const char* phase = string_of(args, "phase");
      self->pages->pointer(area, phase != nullptr ? phase : "",
                           double_of(args, "x"), double_of(args, "y"),
                           int_of(args, "buttons"), double_of(args, "dx"),
                           double_of(args, "dy"));
    }
    respond_ok(call);
  } else if (strcmp(method, "post") == 0) {
    const char* json = string_of(args, "json");
    if (json != nullptr) table->post(web, json);
    respond_ok(call);
  } else if (strcmp(method, "reload") == 0) {
    live->stop_told = false;
    table->reload(web);
    respond_ok(call);
  } else if (strcmp(method, "focus") == 0) {
    // A texture's page gets the window's keys, and its view the focus in
    // its helper, once it may have them (texture_page_input.h).
    if (texture)
      self->pages->focus(area);
    else
      table->focus(web);
    respond_ok(call);
  } else if (strcmp(method, "blur") == 0) {
    // A floating view's keyboard is the system's to move.
    if (texture) self->pages->blur(area);
    respond_ok(call);
  } else if (strcmp(method, "setShortcuts") == 0) {
    std::vector<OcWebShortcut> shortcuts = shortcuts_of(args);
    table->set_shortcuts(web, shortcuts.data(),
                         static_cast<int>(shortcuts.size()));
    respond_ok(call);
  } else if (strcmp(method, "snapshot") == 0) {
    // A texture's page: the last frame it drew, as it was drawn.
    std::vector<uint8_t> bgra;
    int width = 0, height = 0;
    if (texture && self->pages->snapshot(area, &bgra, &width, &height)) {
      FlValue* picture = fl_value_new_map();
      fl_value_set_string_take(picture, "bgra",
                               fl_value_new_uint8_list(bgra.data(), bgra.size()));
      fl_value_set_string_take(picture, "width", fl_value_new_int(width));
      fl_value_set_string_take(picture, "height", fl_value_new_int(height));
      fl_value_set_string_take(picture, "stride", fl_value_new_int(width * 4));
      respond_ok(call, picture);
      return;
    }
    g_object_ref(call);
    table->snapshot(
        web,
        [](void* user, const uint8_t* bgra, int width, int height,
           int stride) {
          auto* call = static_cast<FlMethodCall*>(user);
          FlValue* picture = nullptr;
          if (bgra != nullptr && width > 0 && height > 0 &&
              stride >= width * 4) {
            // The rows are copied once, into the reply.
            picture = fl_value_new_map();
            fl_value_set_string_take(
                picture, "bgra",
                fl_value_new_uint8_list(
                    bgra, static_cast<size_t>(stride) * height));
            fl_value_set_string_take(picture, "width",
                                     fl_value_new_int(width));
            fl_value_set_string_take(picture, "height",
                                     fl_value_new_int(height));
            fl_value_set_string_take(picture, "stride",
                                     fl_value_new_int(stride));
          }
          respond_ok(call, picture);
          g_object_unref(call);
        },
        call);
  } else if (strcmp(method, "takeNote") == 0) {
    const char* script = string_of(args, "script");
    if (script == nullptr) {
      respond_error(call, "failed", "missing arguments");
      return;
    }
    g_object_ref(call);
    table->take_note(
        web, script, static_cast<int>(int_of(args, "wait")),
        [](void* user, const uint8_t* state, size_t state_length,
           const char* url, const char* page) {
          auto* call = static_cast<FlMethodCall*>(user);
          FlValue* note = fl_value_new_map();
          fl_value_set_string_take(
              note, "state",
              state != nullptr ? fl_value_new_uint8_list(state, state_length)
                               : fl_value_new_null());
          fl_value_set_string_take(
              note, "url",
              url != nullptr ? fl_value_new_string(url) : fl_value_new_null());
          fl_value_set_string_take(note, "page",
                                   page != nullptr ? fl_value_new_string(page)
                                                   : fl_value_new_null());
          respond_ok(call, note);
          g_object_unref(call);
        },
        call);
  } else {
    fl_method_call_respond_not_implemented(call, nullptr);
  }
}

}  // namespace

static void opencord_web_area_plugin_dispose(GObject* object) {
  auto* self = OPENCORD_WEB_AREA_PLUGIN(object);
  if (self->areas != nullptr) {
    std::vector<int64_t> areas;
    for (auto& [area, a] : *self->areas) areas.push_back(area);
    for (int64_t area : areas) end_area(self, area);
    delete self->pages;  // stops its helpers, then its compositor
    self->pages = nullptr;
    delete self->areas;
    self->areas = nullptr;
    delete self->plugins;
    delete self->fell_back;
    delete self->pages_why;
    delete self->status_reason;
    delete self->float_reason;
    for (FlMethodCall* call : *self->status_waiting) g_object_unref(call);
    delete self->status_waiting;
    self->status_waiting = nullptr;
  }
  g_clear_object(&self->channel);
  g_clear_object(&self->registrar);
  G_OBJECT_CLASS(opencord_web_area_plugin_parent_class)->dispose(object);
}

static void opencord_web_area_plugin_class_init(
    OpencordWebAreaPluginClass* klass) {
  G_OBJECT_CLASS(klass)->dispose = opencord_web_area_plugin_dispose;
}

static void opencord_web_area_plugin_init(OpencordWebAreaPlugin* self) {
  self->areas = new std::map<int64_t, Area>();
  self->plugins = new std::map<std::string, PluginPages>();
  self->fell_back = new std::set<std::string>();
  self->pages = nullptr;
  self->pages_tried = false;
  self->pages_why = new std::string();
  self->settle_queued = false;
  self->status_known = false;
  self->status_asking = false;
  self->status_available = false;
  self->status_reason = new std::string();
  self->float_reason = new std::string();
  self->status_waiting = new std::vector<FlMethodCall*>();
}

void opencord_web_area_plugin_register_with_registrar(
    FlPluginRegistrar* registrar) {
  OpencordWebAreaPlugin* plugin = OPENCORD_WEB_AREA_PLUGIN(
      g_object_new(opencord_web_area_plugin_get_type(), nullptr));
  // The registrant lets go of its registrar after this call: the view is
  // asked for on each `create`, so the plugin keeps it.
  plugin->registrar = FL_PLUGIN_REGISTRAR(g_object_ref(registrar));
  g_autoptr(FlStandardMethodCodec) codec = fl_standard_method_codec_new();
  plugin->channel =
      fl_method_channel_new(fl_plugin_registrar_get_messenger(registrar),
                            kChannel, FL_METHOD_CODEC(codec));
  fl_method_channel_set_method_call_handler(plugin->channel, method_call,
                                            g_object_ref(plugin),
                                            g_object_unref);
  g_object_unref(plugin);
}
