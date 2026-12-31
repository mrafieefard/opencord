// The remote engine (oc_remote_engine.h): the OcWebApi table over the
// control channel, one page helper per storage directory.
//
// Lifetimes: a Page lives from create to destroy (or the engine's end). A
// Helper is attached to the engine while it serves pages; once it dies or is
// stopped it is detached (its pages are told, its channel deleted on idle)
// and frees itself when its process has been reaped. Nothing here blocks:
// the channel is non-blocking, and stopping is SIGTERM with a 2 s timer to
// SIGKILL.

#include "oc_remote_engine.h"

#include <gio/gio.h>
#include <signal.h>
#include <sys/prctl.h>
#include <sys/socket.h>
#include <unistd.h>

#include <cmath>
#include <cstdlib>
#include <map>
#include <set>
#include <memory>
#include <vector>

#include "oc_control.h"

using oc::control::Channel;
using oc::control::Json;

namespace {

constexpr int64_t kMaxId = int64_t{1} << 53;
constexpr size_t kMaxList = 1024;
constexpr int kMaxSide = 16384;
constexpr guint kKillAfterMs = 2000;
// How long a helper whose channel ended is waited for to exit.
constexpr guint kExitWaitMs = 3000;
using oc::control::kMaxFetchBody;
using oc::control::kMaxReplyBytes;
// A reason the helper gives is cut to this (whole UTF-8 characters).
constexpr size_t kMaxWhy = 256;
// Messages a helper may send for areas it has no page in and hasn't been
// told to close: none is legitimate, a few are tolerated.
constexpr int kMaxForeign = 16;
// A path that doesn't exist: if WAYLAND_SOCKET were ignored, nothing in
// XDG_RUNTIME_DIR is found.
constexpr const char* kNoDisplay = "/nonexistent/opencord-page-helper-display";

struct Helper;

struct Snapshot {
  OcWebSnapshotDone done;
  void* user;
};

struct Note {
  OcWebNoteDone done;
  void* user;
};

struct Page {
  RemoteEngine* engine = nullptr;
  Helper* helper = nullptr;  // null once its helper is gone
  uint64_t serial = 0;
  int64_t area = 0;
  std::string dir;
  const OcWebEvents* events = nullptr;
  void* ctx = nullptr;
  std::map<uint64_t, Snapshot> snapshots;
  std::map<uint64_t, Note> notes;
  // The helper answered `created`: until then only `created` or
  // `create_failed` may come for the page, and after it neither.
  bool created = false;
};

struct Helper {
  RemoteEngine* engine = nullptr;  // null once detached (dead or stopping)
  std::string dir;
  // Null until spawned: a helper waits while the directory's last one is
  // still closing. Until then it holds the child's ends of its connections.
  GSubprocess* process = nullptr;
  int wayland_fd = -1;
  int child_control_fd = -1;
  std::unique_ptr<Channel> channel;
  int client_id = 0;
  std::map<int64_t, Page*> pages;
  // Areas told to close whose `destroyed` hasn't come: their in-flight
  // messages are dropped without counting.
  std::set<int64_t> closing_areas;
  int foreign_left = kMaxForeign;
  guint kill_timer = 0;
  // Its channel ended while it ran: its exit is waited for (OnHelperClosed).
  guint end_timer = 0;
  std::string channel_why;
  bool exited = false;
};

Page* PageOf(OcWeb* web) { return reinterpret_cast<Page*>(web); }
OcWeb* WebOf(Page* page) { return reinterpret_cast<OcWeb*>(page); }

}  // namespace

struct RemoteEngine {
  oc::Compositor* compositor = nullptr;
  std::string helper_path;
  std::string library_path;
  RemoteEngineHooks hooks;
  std::map<std::string, Helper*> helpers;  // attached, by storage dir
  // Detached, not yet reaped: a new helper on their directory waits.
  std::multimap<std::string, Helper*> closing;
  std::map<int64_t, Page*> pages;          // every page, by area
  uint64_t next_id = 0;
  uint64_t next_serial = 0;
};

namespace {

RemoteEngine* g_engine = nullptr;

// --- Helper processes ----------------------------------------------------------

// The channel goes quiet at once (its handlers point at a helper that may
// be freed before the idle runs) and is deleted outside its own dispatch.
void DeleteChannelLater(std::unique_ptr<Channel> channel) {
  if (!channel) return;
  channel->Shutdown();
  g_idle_add(
      [](gpointer data) -> gboolean {
        delete static_cast<Channel*>(data);
        return G_SOURCE_REMOVE;
      },
      channel.release());
}

// Answers what a page still waits for, with nothing (done exactly once).
void AnswerPending(Page* page) {
  auto snapshots = std::move(page->snapshots);
  auto notes = std::move(page->notes);
  page->snapshots.clear();
  page->notes.clear();
  for (auto& [id, s] : snapshots) s.done(s.user, nullptr, 0, 0, 0);
  for (auto& [id, n] : notes) n.done(n.user, nullptr, 0, nullptr, nullptr);
}

// Takes the helper away from the engine: it serves no page from now on.
void Detach(Helper* hp) {
  RemoteEngine* engine = hp->engine;
  if (engine == nullptr) return;
  auto it = engine->helpers.find(hp->dir);
  if (it != engine->helpers.end() && it->second == hp) engine->helpers.erase(it);
  hp->engine = nullptr;
  DeleteChannelLater(std::move(hp->channel));
  if (hp->process != nullptr && !hp->exited) engine->closing.insert({hp->dir, hp});
}

// A helper that never ran: nothing to reap, so it goes at once.
void FreeUnspawned(Helper* hp) {
  if (hp->wayland_fd >= 0) close(hp->wayland_fd);
  if (hp->child_control_fd >= 0) close(hp->child_control_fd);
  DeleteChannelLater(std::move(hp->channel));
  delete hp;
}

// The helper died or broke a rule: it is killed and its pages are told
// (with the signal that ended it, 0 for none).
void Die(Helper* hp, const std::string& why, int signal = 0) {
  RemoteEngine* engine = hp->engine;
  if (engine == nullptr) return;
  if (hp->end_timer != 0) {
    g_source_remove(hp->end_timer);
    hp->end_timer = 0;
  }
  g_warning("opencord page helper for %s: %s", hp->dir.c_str(), why.c_str());
  Detach(hp);
  if (hp->process != nullptr && !hp->exited) g_subprocess_force_exit(hp->process);
  engine->compositor->remove_client(hp->client_id);
  std::vector<std::pair<int64_t, uint64_t>> told;
  for (auto& [area, page] : hp->pages) {
    page->helper = nullptr;
    told.push_back({area, page->serial});
  }
  hp->pages.clear();
  // A callback may destroy pages: each is looked up again.
  for (auto& [area, serial] : told) {
    auto found = engine->pages.find(area);
    if (found == engine->pages.end() || found->second->serial != serial)
      continue;
    AnswerPending(found->second);
    if (engine->hooks.failed)
      engine->hooks.failed(engine->hooks.data, area, why.c_str(), signal);
    found = engine->pages.find(area);
    if (found == engine->pages.end() || found->second->serial != serial)
      continue;
    Page* page = found->second;
    page->events->process_gone(page->ctx, area);
  }
  if (hp->process == nullptr) FreeUnspawned(hp);
}

// The last page closed (or the engine ends): SIGTERM, SIGKILL in 2 s.
void Stop(Helper* hp) {
  if (hp->engine == nullptr) return;
  RemoteEngine* engine = hp->engine;
  Detach(hp);
  if (hp->process == nullptr) {
    engine->compositor->remove_client(hp->client_id);
    FreeUnspawned(hp);
    return;
  }
  if (hp->exited) return;
  g_subprocess_send_signal(hp->process, SIGTERM);
  hp->kill_timer = g_timeout_add(
      kKillAfterMs,
      [](gpointer data) -> gboolean {
        auto* hp = static_cast<Helper*>(data);
        hp->kill_timer = 0;
        if (!hp->exited) g_subprocess_force_exit(hp->process);
        return G_SOURCE_REMOVE;
      },
      hp);
}

void OnHelperMessage(void* data, const Json& m);
void OnHelperClosed(void* data, const std::string& why);
bool Spawn(RemoteEngine* engine, Helper* hp, std::string* why);

// `gone` has been reaped: it leaves `closing`, and a helper waiting for the
// last one closing on `dir` starts.
void StartWaiting(const std::string& dir, Helper* gone) {
  RemoteEngine* engine = g_engine;
  if (engine == nullptr) return;
  auto range = engine->closing.equal_range(dir);
  for (auto it = range.first; it != range.second; ++it) {
    if (it->second == gone) {
      engine->closing.erase(it);
      break;
    }
  }
  if (engine->closing.count(dir) != 0) return;
  auto found = engine->helpers.find(dir);
  if (found != engine->helpers.end() && found->second->process == nullptr) {
    Helper* waiting = found->second;
    std::string why;
    if (!Spawn(engine, waiting, &why)) Die(waiting, why);
  }
  // Nothing runs on the directory any more (a late spawn that failed
  // included): an in-app view may be made on it now.
  if (engine->closing.count(dir) == 0 && engine->helpers.count(dir) == 0 &&
      engine->hooks.released)
    engine->hooks.released(engine->hooks.data, dir.c_str());
}

// How a helper ended: "the page helper exited with N" or "... on signal N".
std::string EndedWhy(bool signaled, int value) {
  return std::string("the page helper exited") +
         (signaled ? " on signal " : " with ") + std::to_string(value);
}

void OnExited(GObject*, GAsyncResult* result, gpointer data) {
  auto* hp = static_cast<Helper*>(data);
  hp->exited = true;
  if (hp->end_timer != 0) {
    g_source_remove(hp->end_timer);
    hp->end_timer = 0;
  }
  GError* error = nullptr;
  g_subprocess_wait_finish(hp->process, result, &error);
  if (error) g_error_free(error);
  if (hp->engine != nullptr) {
    if (g_subprocess_get_if_signaled(hp->process)) {
      const int signal = g_subprocess_get_term_sig(hp->process);
      Die(hp, EndedWhy(true, signal), signal);
    } else if (g_subprocess_get_if_exited(hp->process)) {
      Die(hp, EndedWhy(false, g_subprocess_get_exit_status(hp->process)));
    } else {
      Die(hp, "the page helper exited");
    }
  }
  if (hp->kill_timer != 0) g_source_remove(hp->kill_timer);
  g_object_unref(hp->process);
  DeleteChannelLater(std::move(hp->channel));
  StartWaiting(hp->dir, hp);
  delete hp;
}

// --- Messages from a helper ----------------------------------------------------

// A reason from the helper, at most kMaxWhy bytes (it is logged and shown).
std::string ShortWhy(const std::string& why) {
  if (why.size() <= kMaxWhy) return why;
  size_t end = kMaxWhy;
  // Back to the start of a character (the channel's strings are UTF-8).
  while (end > 0 && (static_cast<unsigned char>(why[end]) & 0xC0) == 0x80) --end;
  return why.substr(0, end) + "...";
}

using oc::control::GetBool;
using oc::control::GetBytes;
using oc::control::GetInt;
using oc::control::GetString;
using oc::control::GetStringOrNull;
using oc::control::GetStrings;

// Handles one message of `page`'s helper; false, with `*why`, when it
// breaks the rules.
bool PageMessage(Helper* hp, Page* page, const std::string& name,
                 const Json& m, std::string* why) {
  RemoteEngine* engine = hp->engine;
  const OcWebEvents* ev = page->events;
  void* ctx = page->ctx;
  const int64_t area = page->area;
  int64_t id = 0, press = 0;
  const std::string *a = nullptr, *b = nullptr;
  // Created exactly once, before anything else about the page.
  bool answer = name == "created" || name == "create_failed";
  if (answer == page->created) {
    *why = "a " + ShortWhy(name) + " out of order";
    return false;
  }
  if (name == "created") {
    page->created = true;
    if (engine->hooks.created) engine->hooks.created(engine->hooks.data, area);
  } else if (name == "create_failed") {
    if (!GetString(m, "why", &a)) return false;
    std::string reason = ShortWhy(*a);
    // The page won't be: it leaves the helper, which serves the others.
    hp->pages.erase(area);
    page->helper = nullptr;
    uint64_t serial = page->serial;
    AnswerPending(page);
    if (engine->hooks.failed)
      engine->hooks.failed(engine->hooks.data, area, reason.c_str(), 0);
    auto found = engine->pages.find(area);
    if (found != engine->pages.end() && found->second->serial == serial)
      ev->process_gone(ctx, area);
    if (hp->pages.empty() && hp->engine) Stop(hp);
  } else if (name == "fetch") {
    bool media = false;
    if (!GetInt(m, "id", 1, kMaxId, &id) || !GetString(m, "url", &a) ||
        !GetStringOrNull(m, "range", &b) || !GetBool(m, "media", &media))
      return false;
    ev->fetch(ctx, area, static_cast<uint64_t>(id), a->c_str(),
              b ? b->c_str() : nullptr, media ? 1 : 0);
  } else if (name == "loaded") {
    ev->loaded(ctx, area);
  } else if (name == "load_failed") {
    if (!GetString(m, "message", &a)) return false;
    ev->load_failed(ctx, area, a->c_str());
  } else if (name == "process_gone") {
    // The page's web process, not the helper: the page stays, as today.
    int64_t reason = -1;
    if (!GetInt(m, "reason", 0, INT32_MAX, &reason)) reason = -1;
    if (engine->hooks.web_process_ended)
      engine->hooks.web_process_ended(engine->hooks.data, area,
                                      static_cast<int>(reason));
    ev->process_gone(ctx, area);
  } else if (name == "navigation_blocked") {
    if (!GetString(m, "url", &a)) return false;
    ev->navigation_blocked(ctx, area, a->c_str());
  } else if (name == "open_link") {
    if (!GetString(m, "url", &a) ||
        !GetInt(m, "since_press_ms", -1, INT64_MAX, &press))
      return false;
    ev->open_link(ctx, area, a->c_str(), press);
  } else if (name == "message") {
    if (!GetString(m, "json", &a) ||
        !GetInt(m, "since_press_ms", -1, INT64_MAX, &press))
      return false;
    ev->message(ctx, area, a->c_str(), press);
  } else if (name == "dialog") {
    const std::string *kind = nullptr, *text = nullptr;
    if (!GetInt(m, "id", 1, kMaxId, &id) || !GetString(m, "kind", &kind) ||
        !GetString(m, "message", &a) || !GetStringOrNull(m, "default_text", &text))
      return false;
    if (*kind != "alert" && *kind != "confirm" && *kind != "prompt")
      return false;
    ev->dialog(ctx, area, static_cast<uint64_t>(id), kind->c_str(), a->c_str(),
               text ? text->c_str() : nullptr);
  } else if (name == "choose_files") {
    std::vector<std::string> accept;
    bool multiple = false;
    if (!GetInt(m, "id", 1, kMaxId, &id) ||
        !GetStrings(m, "accept", kMaxList, &accept) ||
        !GetBool(m, "multiple", &multiple))
      return false;
    std::vector<const char*> ptrs;
    for (auto& s : accept) ptrs.push_back(s.c_str());
    ev->choose_files(ctx, area, static_cast<uint64_t>(id), ptrs.data(),
                     static_cast<int>(ptrs.size()), multiple ? 1 : 0);
  } else if (name == "focus") {
    bool focused = false;
    if (!GetBool(m, "focused", &focused)) return false;
    ev->focus(ctx, area, focused ? 1 : 0);
  } else if (name == "shortcut") {
    int64_t index = 0;
    if (!GetInt(m, "index", 0, INT32_MAX, &index)) return false;
    ev->shortcut(ctx, area, static_cast<int>(index));
  } else if (name == "snapshot_done") {
    std::vector<uint8_t> bgra;
    bool present = false;
    if (!GetInt(m, "id", 1, kMaxId, &id) ||
        !GetBytes(m, "bgra", kMaxReplyBytes, &bgra, &present))
      return false;
    int64_t w = 0, h = 0, stride = 0;
    if (present &&
        (!GetInt(m, "width", 1, kMaxSide, &w) ||
         !GetInt(m, "height", 1, kMaxSide, &h) ||
         !GetInt(m, "stride", w * 4, w * 4 + 64, &stride) ||
         static_cast<size_t>(stride * h) != bgra.size()))
      return false;
    auto found = page->snapshots.find(static_cast<uint64_t>(id));
    if (found == page->snapshots.end()) return true;  // answered already
    Snapshot s = found->second;
    page->snapshots.erase(found);
    s.done(s.user, present ? bgra.data() : nullptr, static_cast<int>(w),
           static_cast<int>(h), static_cast<int>(stride));
  } else if (name == "note_done") {
    std::vector<uint8_t> state;
    bool present = false;
    if (!GetInt(m, "id", 1, kMaxId, &id) ||
        !GetBytes(m, "state", kMaxReplyBytes, &state, &present) ||
        !GetStringOrNull(m, "url", &a) || !GetStringOrNull(m, "page", &b))
      return false;
    auto found = page->notes.find(static_cast<uint64_t>(id));
    if (found == page->notes.end()) return true;
    Note n = found->second;
    page->notes.erase(found);
    n.done(n.user, present && !state.empty() ? state.data() : nullptr,
           present ? state.size() : 0, a ? a->c_str() : nullptr,
           b ? b->c_str() : nullptr);
  } else {
    return false;
  }
  return true;
}

void OnHelperMessage(void* data, const Json& m) {
  auto* hp = static_cast<Helper*>(data);
  if (hp->engine == nullptr) return;
  const std::string* name = nullptr;
  if (!GetString(m, "name", &name)) {
    Die(hp, "a message without a name");
    return;
  }
  if (*name == "ready") return;
  if (*name == "failed") {
    const std::string* why = nullptr;
    Die(hp, GetString(m, "why", &why)
                ? "the page helper failed: " + ShortWhy(*why)
                : "the page helper failed");
    return;
  }
  int64_t area = 0;
  if (!GetInt(m, "area", INT64_MIN, INT64_MAX, &area)) {
    Die(hp, "a bad " + ShortWhy(*name));
    return;
  }
  // Only its own pages: a page that is gone, or another helper's, is
  // nothing to it.
  auto found = hp->pages.find(area);
  if (found == hp->pages.end()) {
    auto closing = hp->closing_areas.find(area);
    if (closing != hp->closing_areas.end()) {
      // In flight when the page closed; `destroyed` is the last of them.
      if (*name == "destroyed") hp->closing_areas.erase(closing);
      return;
    }
    if (--hp->foreign_left < 0)
      Die(hp, "too many messages for pages it doesn't have");
    return;
  }
  std::string copy = *name;
  std::string why = "a bad " + ShortWhy(copy);
  if (!PageMessage(hp, found->second, copy, m, &why)) Die(hp, why);
}

// A helper's channel ended. One that died closed it as it went, and its
// pages should hear how it ended (a signal, above all: a sandbox that
// couldn't start), which comes with its exit: it is waited for, up to
// kExitWaitMs, and ended then. A core dump isn't part of that wait: the
// kernel keeps a dying helper's files open, this channel included, until the
// dump is handed over, so neither this nor OnExited runs before that. The
// helper keeps itself from dumping (oc_web_helper.cc, LimitCoreDumps).
void OnHelperClosed(void* data, const std::string& why) {
  auto* hp = static_cast<Helper*>(data);
  if (hp->process == nullptr || hp->exited) {
    Die(hp, "its channel ended: " + why);
    return;
  }
  if (hp->end_timer != 0) return;
  hp->channel_why = why;
  hp->end_timer = g_timeout_add(
      kExitWaitMs,
      [](gpointer data) -> gboolean {
        auto* hp = static_cast<Helper*>(data);
        hp->end_timer = 0;
        Die(hp, "its channel ended: " + hp->channel_why);
        return G_SOURCE_REMOVE;
      },
      hp);
}

void ChildSetup(gpointer) {
  // The helper goes with the app, even if the app can't stop it.
  prctl(PR_SET_PDEATHSIG, SIGKILL);
}

// Starts the helper's process; false with `*why`. Its two fds go to the
// child either way.
bool Spawn(RemoteEngine* engine, Helper* hp, std::string* why) {
  GSubprocessLauncher* launcher =
      g_subprocess_launcher_new(G_SUBPROCESS_FLAGS_NONE);
  // The app's environment minus the desktop's display (XDG_RUNTIME_DIR and
  // the session bus are kept, for sound and portals).
  gchar** env = g_get_environ();
  env = g_environ_setenv(env, "WAYLAND_SOCKET", "3", TRUE);
  env = g_environ_setenv(env, "WAYLAND_DISPLAY", kNoDisplay, TRUE);
  env = g_environ_setenv(env, "GDK_BACKEND", "wayland", TRUE);
  env = g_environ_unsetenv(env, "DISPLAY");
  env = g_environ_unsetenv(env, "WEBKIT_INSPECTOR_SERVER");
  env = g_environ_unsetenv(env, "WEBKIT_INSPECTOR_HTTP_SERVER");
  g_subprocess_launcher_set_environ(launcher, env);
  g_strfreev(env);
  // Only these two reach it: every other fd of the app is closed in it.
  g_subprocess_launcher_take_fd(launcher, hp->wayland_fd, 3);
  g_subprocess_launcher_take_fd(launcher, hp->child_control_fd, 4);
  hp->wayland_fd = hp->child_control_fd = -1;
  g_subprocess_launcher_set_child_setup(launcher, ChildSetup, nullptr, nullptr);
  const char* argv[] = {engine->helper_path.c_str(), "--control-fd", "4",
                        "--library", engine->library_path.c_str(), nullptr};
  GError* error = nullptr;
  GSubprocess* process = g_subprocess_launcher_spawnv(launcher, argv, &error);
  g_object_unref(launcher);  // closes its copies of the two fds
  if (process == nullptr) {
    *why = "can't start the page helper " + engine->helper_path + ": " +
           (error ? error->message : "?");
    if (error) g_error_free(error);
    return false;
  }
  hp->process = process;
  g_subprocess_wait_async(process, nullptr, OnExited, hp);
  return true;
}

// A helper for `dir`, attached. Its process starts now, or, while the
// directory's last helper is still closing, once that one has exited: two
// WebKit processes on one directory would corrupt it. Messages for it wait
// in its channel meanwhile.
Helper* StartHelper(RemoteEngine* engine, const std::string& dir,
                    std::string* why) {
  int client_id = 0;
  int wayland = engine->compositor->add_client(&client_id);
  if (wayland < 0) {
    *why = "the page compositor won't take another helper";
    return nullptr;
  }
  int control[2];
  if (socketpair(AF_UNIX, SOCK_STREAM | SOCK_CLOEXEC, 0, control) != 0) {
    close(wayland);
    engine->compositor->remove_client(client_id);
    *why = std::string("no control channel: ") + g_strerror(errno);
    return nullptr;
  }
  auto* hp = new Helper();
  hp->engine = engine;
  hp->dir = dir;
  hp->client_id = client_id;
  hp->wayland_fd = wayland;
  hp->child_control_fd = control[1];
  Channel::Handlers handlers;
  handlers.data = hp;
  handlers.message = OnHelperMessage;
  handlers.closed = OnHelperClosed;
  // Fetch answers up to kMaxFetchBody go out (the helper reads messages
  // of kMaxAppMessage); what comes back is held to kMaxMessage.
  oc::control::ChannelLimits limits;
  limits.max_send_message = oc::control::kMaxAppMessage;
  hp->channel = std::make_unique<Channel>(control[0], handlers, limits);
  if (engine->closing.count(dir) == 0 && !Spawn(engine, hp, why)) {
    engine->compositor->remove_client(client_id);
    FreeUnspawned(hp);
    return nullptr;
  }
  engine->helpers[dir] = hp;
  return hp;
}

// Sends to the page's helper; false when the page is dead.
bool SendTo(Page* page, const Json& m) {
  if (page->helper == nullptr || !page->helper->channel) return false;
  return page->helper->channel->Send(m);
}

Json Call(const char* name, Page* page) {
  Json m = Json::Object();
  m.set("name", Json::String(name));
  m.set("area", Json::Int(page->area));
  return m;
}

double Finite(double v) { return std::isfinite(v) ? v : 0; }

// --- The table -----------------------------------------------------------------

OcWeb* Create(GtkWidget*, int64_t area, const char* storage_dir,
              const char* origin, const char* entry_url,
              const char* init_script, int, const uint8_t* restore_state,
              size_t restore_length, const OcWebEvents* events, void* ctx,
              char** error) {
  RemoteEngine* engine = g_engine;
  auto fail = [&](const std::string& why) -> OcWeb* {
    if (error) *error = g_strdup(why.c_str());
    return nullptr;
  };
  if (engine == nullptr) return fail("no remote engine");
  if (storage_dir == nullptr || *storage_dir == '\0' || origin == nullptr ||
      entry_url == nullptr || init_script == nullptr || events == nullptr)
    return fail("missing arguments");
  if (engine->pages.count(area)) return fail("that area has a page");
  Helper* hp = nullptr;
  auto found = engine->helpers.find(storage_dir);
  if (found != engine->helpers.end()) {
    hp = found->second;
  } else {
    std::string why;
    hp = StartHelper(engine, storage_dir, &why);
    if (hp == nullptr) return fail(why);
  }
  auto* page = new Page();
  page->engine = engine;
  page->helper = hp;
  page->serial = ++engine->next_serial;
  page->area = area;
  page->dir = storage_dir;
  page->events = events;
  page->ctx = ctx;
  hp->pages[area] = page;
  engine->pages[area] = page;
  // Before the helper hears of it: its window binds to the area only if
  // this client is expected there.
  engine->compositor->expect_area(hp->client_id, area);
  Json m = Call("create", page);
  m.set("storage_dir", Json::String(storage_dir));
  m.set("origin", Json::String(origin));
  m.set("entry_url", Json::String(entry_url));
  m.set("init_script", Json::String(init_script));
  // Developer tools are off in the helper: `dev_tools` isn't sent.
  m.set("restore_state", restore_length <= kMaxReplyBytes
                             ? Json::Bytes(restore_state, restore_length)
                             : Json());
  if (!SendTo(page, m)) {
    // Too big to send: without the note, as a page whose note is unusable.
    m.set("restore_state", Json());
    SendTo(page, m);
  }
  return WebOf(page);
}

void SetFrame(OcWeb* web, double x, double y, double width, double height,
              double clip_x, double clip_y, double clip_width,
              double clip_height, int visible, double top_radius,
              double bottom_radius, int interactive) {
  Page* page = PageOf(web);
  Json m = Call("set_frame", page);
  m.set("x", Json::Double(Finite(x)));
  m.set("y", Json::Double(Finite(y)));
  m.set("width", Json::Double(Finite(width)));
  m.set("height", Json::Double(Finite(height)));
  m.set("clip_x", Json::Double(Finite(clip_x)));
  m.set("clip_y", Json::Double(Finite(clip_y)));
  m.set("clip_width", Json::Double(Finite(clip_width)));
  m.set("clip_height", Json::Double(Finite(clip_height)));
  m.set("visible", Json::Bool(visible != 0));
  m.set("top_radius", Json::Double(Finite(top_radius)));
  m.set("bottom_radius", Json::Double(Finite(bottom_radius)));
  m.set("interactive", Json::Bool(interactive != 0));
  SendTo(page, m);
}

void Post(OcWeb* web, const char* json) {
  Page* page = PageOf(web);
  if (json == nullptr) return;
  Json m = Call("post", page);
  m.set("json", Json::String(json));
  if (!SendTo(page, m) && page->helper)
    g_warning("opencord page helper: a post with no room to send was dropped");
}

void Reload(OcWeb* web) { SendTo(PageOf(web), Call("reload", PageOf(web))); }

void Focus(OcWeb* web) { SendTo(PageOf(web), Call("focus", PageOf(web))); }

void TakeSnapshot(OcWeb* web, OcWebSnapshotDone done, void* user) {
  Page* page = PageOf(web);
  uint64_t id = ++page->engine->next_id;
  Json m = Call("snapshot", page);
  m.set("id", Json::Int(static_cast<int64_t>(id)));
  page->snapshots[id] = Snapshot{done, user};
  if (!SendTo(page, m)) {
    page->snapshots.erase(id);
    done(user, nullptr, 0, 0, 0);
  }
}

void TakeNote(OcWeb* web, const char* script, int wait_ms, OcWebNoteDone done,
              void* user) {
  Page* page = PageOf(web);
  uint64_t id = ++page->engine->next_id;
  Json m = Call("take_note", page);
  m.set("id", Json::Int(static_cast<int64_t>(id)));
  m.set("script", Json::String(script ? script : ""));
  m.set("wait_ms", Json::Int(CLAMP(wait_ms, 0, 600000)));
  page->notes[id] = Note{done, user};
  if (!SendTo(page, m)) {
    page->notes.erase(id);
    done(user, nullptr, 0, nullptr, nullptr);
  }
}

void SetShortcuts(OcWeb* web, const OcWebShortcut* list, int n) {
  Page* page = PageOf(web);
  Json items = Json::Array();
  for (int i = 0; i < n && static_cast<size_t>(i) < kMaxList; i++) {
    Json s = Json::Object();
    s.set("key", Json::Int(list[i].key));
    s.set("control", Json::Bool(list[i].control != 0));
    s.set("shift", Json::Bool(list[i].shift != 0));
    s.set("alt", Json::Bool(list[i].alt != 0));
    s.set("meta", Json::Bool(list[i].meta != 0));
    items.push(std::move(s));
  }
  Json m = Call("set_shortcuts", page);
  m.set("list", std::move(items));
  SendTo(page, m);
}

void AnswerFetch(OcWeb* web, uint64_t id, int status, const char* const* names,
                 const char* const* values, int n_headers, const uint8_t* body,
                 size_t length, const char* file_path, int64_t file_offset,
                 int64_t file_length) {
  Page* page = PageOf(web);
  if (page->helper == nullptr || !page->helper->channel) return;
  // Bigger than the app answers whole (webAreaWholeFileBytes): refused,
  // as the in-process page refuses it.
  bool too_big = file_path == nullptr && body != nullptr && length > kMaxFetchBody;
  // No room in the helper's queue (other big answers wait): this request
  // fails, as a network error would, and the helper and its pages go on.
  // Checked before the body is made base64 for nothing.
  if (!too_big && file_path == nullptr && body != nullptr &&
      length / 3 * 4 + 64 * 1024 > page->helper->channel->room())
    too_big = true;
  Json m = Call("answer_fetch", page);
  m.set("id", Json::Int(static_cast<int64_t>(id)));
  m.set("status", Json::Int(status));
  Json n = Json::Array(), v = Json::Array();
  for (int i = 0; i < n_headers && static_cast<size_t>(i) < kMaxList; i++) {
    n.push(Json::String(names[i] ? names[i] : ""));
    v.push(Json::String(values[i] ? values[i] : ""));
  }
  m.set("names", std::move(n));
  m.set("values", std::move(v));
  // Exactly one of the body and the file is used (oc_web_abi.h).
  m.set("body", file_path == nullptr && !too_big
                    ? Json::Bytes(body ? body : reinterpret_cast<const uint8_t*>(""),
                                  body ? length : 0)
                    : Json());
  m.set("file_path", Json::StringOrNull(file_path));
  m.set("file_offset", Json::Int(file_offset));
  m.set("file_length", Json::Int(file_length));
  if (!too_big && SendTo(page, m)) return;
  // Too big for the channel: the request ends with an error.
  Json refused = Call("answer_fetch", page);
  refused.set("id", Json::Int(static_cast<int64_t>(id)));
  refused.set("status", Json::Int(-1));
  refused.set("names", Json::Array());
  refused.set("values", Json::Array());
  refused.set("body", Json());
  refused.set("file_path", Json());
  refused.set("file_offset", Json::Int(-1));
  refused.set("file_length", Json::Int(0));
  SendTo(page, refused);
}

void AnswerDialog(OcWeb* web, uint64_t id, int ok, const char* text) {
  Page* page = PageOf(web);
  Json m = Call("answer_dialog", page);
  m.set("id", Json::Int(static_cast<int64_t>(id)));
  m.set("ok", Json::Bool(ok != 0));
  m.set("text", Json::StringOrNull(text));
  SendTo(page, m);
}

void AnswerFiles(OcWeb* web, uint64_t id, const char* const* paths, int n) {
  Page* page = PageOf(web);
  Json m = Call("answer_files", page);
  m.set("id", Json::Int(static_cast<int64_t>(id)));
  Json list = Json::Array();
  for (int i = 0; i < n && static_cast<size_t>(i) < kMaxList; i++)
    list.push(Json::String(paths[i] ? paths[i] : ""));
  m.set("paths", std::move(list));
  SendTo(page, m);
}

void FreePage(Page* page) {
  RemoteEngine* engine = page->engine;
  auto found = engine->pages.find(page->area);
  if (found != engine->pages.end() && found->second == page)
    engine->pages.erase(found);
  delete page;
}

void Destroy(OcWeb* web) {
  Page* page = PageOf(web);
  Helper* hp = page->helper;
  if (hp != nullptr) {
    SendTo(page, Call("destroy", page));
    hp->closing_areas.insert(page->area);
    hp->pages.erase(page->area);
    page->helper = nullptr;
  }
  AnswerPending(page);
  FreePage(page);
  if (hp != nullptr && hp->pages.empty()) Stop(hp);
}

const OcWebApi kApi = {
    OC_WEB_ABI_VERSION, Create,       SetFrame,     Post,
    Reload,             Focus,        TakeSnapshot, TakeNote,
    SetShortcuts,       AnswerFetch,  AnswerDialog, AnswerFiles,
    Destroy,
};

}  // namespace

RemoteEngine* remote_engine_new(oc::Compositor* compositor,
                                const std::string& helper_path,
                                const std::string& library_path) {
  if (g_engine != nullptr || compositor == nullptr) return nullptr;
  g_engine = new RemoteEngine();
  g_engine->compositor = compositor;
  g_engine->helper_path = helper_path;
  g_engine->library_path = library_path;
  return g_engine;
}

const OcWebApi* remote_engine_api(RemoteEngine* engine) {
  return engine != nullptr ? &kApi : nullptr;
}

void remote_engine_set_hooks(RemoteEngine* engine,
                             const RemoteEngineHooks& hooks) {
  if (engine != nullptr) engine->hooks = hooks;
}

bool remote_engine_dir_busy(RemoteEngine* engine,
                            const std::string& storage_dir) {
  if (engine == nullptr) return false;
  return engine->helpers.count(storage_dir) != 0 ||
         engine->closing.count(storage_dir) != 0;
}

std::vector<int> remote_engine_helper_pids(RemoteEngine* engine) {
  std::vector<int> pids;
  if (engine == nullptr) return pids;
  auto add = [&](Helper* hp) {
    if (hp->process == nullptr || hp->exited) return;
    const char* id = g_subprocess_get_identifier(hp->process);
    if (id != nullptr) pids.push_back(atoi(id));
  };
  for (auto& [dir, hp] : engine->helpers) add(hp);
  for (auto& [dir, hp] : engine->closing) add(hp);
  return pids;
}

void remote_engine_free(RemoteEngine* engine) {
  if (engine == nullptr) return;
  std::vector<Helper*> helpers;
  for (auto& [dir, hp] : engine->helpers) helpers.push_back(hp);
  for (Helper* hp : helpers) {
    for (auto& [area, page] : hp->pages) page->helper = nullptr;
    hp->pages.clear();
    Stop(hp);
  }
  std::vector<Page*> pages;
  for (auto& [area, page] : engine->pages) pages.push_back(page);
  for (Page* page : pages) {
    AnswerPending(page);
    FreePage(page);
  }
  if (g_engine == engine) g_engine = nullptr;
  delete engine;
}
