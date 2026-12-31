// What the plugin's two files share (opencord_web_area_plugin.cc: the
// channel and the in-app pages; plugin_inside.cc: pages drawn inside
// Flutter, and the choice between the two kinds).
#pragma once

#include <flutter_linux/flutter_linux.h>
#include <gtk/gtk.h>

#include <map>
#include <set>
#include <string>
#include <vector>

#include "include/opencord_web_area/opencord_web_area_plugin.h"
#include "oc_web_abi.h"
#include "texture_page.h"
#include "web_process_end.h"

// Where a page is in its life.
enum class AreaState {
  kFloating,  // an in-app view floating over Flutter (today's page)
  kTexture,   // a page in a helper, drawn in a Flutter texture
  kMaking,    // asked of a helper; `create` answered once it is made
  kFellBack,  // its helper failed before it drew: the choice decides
  kWaiting,   // to be made floating once no helper runs on its directory
  kFailed,    // answered, but no page: its error state was told to Dart
};

struct Area {
  AreaState state = AreaState::kWaiting;
  OcWeb* web = nullptr;  // live in kFloating, kTexture and kMaking
  const OcWebApi* table = nullptr;  // the in-app library's or the helpers'
  std::string dir;
  int64_t texture_id = 0;
  // `create`'s call, until it is answered; its arguments, until the page
  // floats or is forgotten (a page in a helper may come back floating).
  FlMethodCall* answer = nullptr;
  FlValue* args = nullptr;
  std::string why;  // why it fell back
  // WebKit's reason for the end of its web process, from its helper.
  int web_process_end = oc::kWebProcessEndUnknown;
  // The log says that it stopped: once, until it is loaded again.
  bool stop_told = false;
};

// One plugin's pages: one storage directory, one kind for all of them
// until the last closes.
struct PluginPages {
  bool texture = false;
  int pages = 0;
};

struct _OpencordWebAreaPlugin {
  GObject parent_instance;
  FlPluginRegistrar* registrar;
  FlMethodChannel* channel;
  std::map<int64_t, Area>* areas;
  std::map<std::string, PluginPages>* plugins;
  // Plugins (storage directories) whose helper failed before its page drew:
  // their pages float for the rest of the run.
  std::set<std::string>* fell_back;
  // Pages drawn inside Flutter: the module, made on the first `inside`
  // create (null when it couldn't be, with why).
  oc::TexturePages* pages;
  bool pages_tried;
  std::string* pages_why;
  bool settle_queued;
  // `insideStatus`: asked once, answered to every call waiting.
  bool status_known;
  bool status_asking;
  bool status_available;
  std::string* status_reason;
  // Available, but the pages of some plugins float for the rest of the run
  // (`fell_back`): why the last of them does. Empty: none do.
  std::string* float_reason;
  std::vector<FlMethodCall*>* status_waiting;
};

// --- Shared helpers (opencord_web_area_plugin.cc) ---------------------------

FlValue* lookup(FlValue* map, const char* key);
int64_t int_of(FlValue* map, const char* key, int64_t otherwise = 0);
double double_of(FlValue* map, const char* key);
const char* string_of(FlValue* map, const char* key);
bool bool_of(FlValue* map, const char* key);
std::vector<OcWebShortcut> shortcuts_of(FlValue* map);
// `<storageRoot>/<storageId>`, or empty when the id could leave the root.
std::string storage_dir(FlValue* args);
void respond_error(FlMethodCall* call, const char* code, const char* message);
void respond_ok(FlMethodCall* call, FlValue* value = nullptr);
// Native → Dart, with no answer wanted; takes `args`.
void tell(OpencordWebAreaPlugin* self, const char* method, FlValue* args);
// A line for the app's log (and the process's); control characters in it
// become spaces.
void tell_log(OpencordWebAreaPlugin* self, const std::string& text);
// The plugin of a page, for the log: its storage directory's name.
std::string plugin_id(const Area& a);
// The log's line for a page that stopped after it was made, once for each
// time (Area::stop_told).
void tell_stopped(OpencordWebAreaPlugin* self, Area* a, const std::string& why);
// The directory this plugin's library is in (the bundle's lib/).
std::string library_dir();
// The page events, for both kinds of page (ctx: the plugin).
extern const OcWebEvents kEvents;
// The page area that is live (made, floating or in a texture), or null.
Area* live_area(OpencordWebAreaPlugin* self, int64_t area);
// Makes `area`'s in-app floating view from its kept `create` arguments, and
// answers its `create` (or, one already answered, tells Dart its surface
// is floating now); on failure see fail_area.
void make_floating(OpencordWebAreaPlugin* self, int64_t area);
// A page that won't be: its waiting `create` gets the error and the area
// goes; one already answered keeps its area (kFailed, Dart disposes it)
// and Dart hears `loadFailed` with `message`.
void fail_area(OpencordWebAreaPlugin* self, int64_t area, const char* code,
               const char* message);
// Ends a page whatever its state, and forgets it.
void end_area(OpencordWebAreaPlugin* self, int64_t area);

// --- Pages inside Flutter, the choice (plugin_inside.cc) ----------------------

void inside_status(OpencordWebAreaPlugin* self, FlMethodCall* call);
void create_area(OpencordWebAreaPlugin* self, FlMethodCall* call,
                 FlValue* args);
// Answers a call that waits for its page, or drops the area, then
// forgets the area's plugin count.
void forget_area(OpencordWebAreaPlugin* self, int64_t area);
// Every page ended, the helpers stopped: the app is closing.
void stop_inside(OpencordWebAreaPlugin* self);
