// What the plugin's two files share (opencord_web_area_plugin.cc: the
// channel and the in-app pages; plugin_inside.cc: pages drawn inside
// Flutter, and the choice between the two kinds).
#pragma once

#include <flutter_linux/flutter_linux.h>
#include <gtk/gtk.h>

#include <map>
#include <string>
#include <vector>

#include "include/opencord_web_area/opencord_web_area_plugin.h"
#include "oc_web_abi.h"
#include "texture_page.h"

// Where a page is in its life.
enum class AreaState {
  kFloating,  // an in-app view floating over Flutter (today's page)
  kTexture,   // a page in a helper, drawn in a Flutter texture
  kMaking,    // asked of a helper; `create` answered once it is made
  kFellBack,  // its helper failed before it was made: the choice decides
  kWaiting,   // to be made floating once no helper runs on its directory
};

struct Area {
  AreaState state = AreaState::kWaiting;
  OcWeb* web = nullptr;  // live in kFloating, kTexture and kMaking
  const OcWebApi* table = nullptr;  // the in-app library's or the helpers'
  std::string dir;
  int64_t texture_id = 0;
  // `create`'s call and arguments, until it is answered.
  FlMethodCall* answer = nullptr;
  FlValue* args = nullptr;
  std::string why;  // why it fell back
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
// A line for the app's log (and the process's).
void tell_log(OpencordWebAreaPlugin* self, const std::string& line);
// The directory this plugin's library is in (the bundle's lib/).
std::string library_dir();
// The page events, for both kinds of page (ctx: the plugin).
extern const OcWebEvents kEvents;
// The page area that is live (made, floating or in a texture), or null.
Area* live_area(OpencordWebAreaPlugin* self, int64_t area);
// Makes `area`'s in-app floating view from its kept `create` call and
// answers that call; on failure the area goes.
void make_floating(OpencordWebAreaPlugin* self, int64_t area);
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
