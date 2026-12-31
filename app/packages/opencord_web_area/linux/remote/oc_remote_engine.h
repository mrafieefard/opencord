// The remote engine (Linux compositor pages plan, Task 3): an OcWebApi table
// whose calls are control-channel messages to a page helper, so the plugin
// drives a page in a helper as it drives one in the app.
//
// One helper per storage directory (one plugin): two WebKit processes on
// one directory would corrupt it. Each page is a toplevel of its helper,
// shown in its area by the compositor.
//
// The order, for each page:
//   1. create(): finds or starts the helper for the storage directory, has
//      the compositor expect that helper in the area, and asks the helper
//      for the page. Null with `*error` only when that can't even start
//      (the helper won't run, the compositor refuses another client, the
//      area is taken, an argument is missing).
//   2. Compositor::set_size(area, ...) before the page's first set_frame:
//      the helper shows the page's window at its first set_frame, and a
//      toplevel the compositor can't size by its first buffer is closed.
//   3. set_frame(): the page fills its window. Only the size, `visible`
//      and `interactive` count; position, clip and corners belong to
//      whoever draws the texture.
// `overlay` and `dev_tools` are ignored: developer tools are off in the
// helper.
//
// A helper that dies, breaks the channel's rules or stops reading is ended
// (SIGKILL) and every page of it gets events->process_gone; calls on those
// pages do nothing (snapshot and take_note answer at once, with nothing),
// and the next create for that directory starts a new helper. The last
// page's destroy stops its helper: SIGTERM, then SIGKILL after 2 s. A new
// helper for a directory whose last one hasn't exited yet starts only once
// it has (its pages' calls wait in the channel): never two at once.
//
// Everything runs on the GLib main context that was the thread's default
// when remote_engine_new was called. The helper's environment is the app's,
// minus the desktop's display: WAYLAND_SOCKET is its compositor connection,
// WAYLAND_DISPLAY a path that doesn't exist, no DISPLAY, GDK_BACKEND=wayland.
#pragma once

#include <stdint.h>

#include <string>
#include <vector>

#include "oc_compositor.h"
#include "oc_web_abi.h"

struct RemoteEngine;

// What OcWebEvents can't say, for the plugin's choice between kinds.
struct RemoteEngineHooks {
  void* data = nullptr;
  // The helper made the page of `area` (Task 4 answers `create` then).
  void (*created)(void* data, int64_t area) = nullptr;
  // The page of `area` won't be made or is gone with its helper: why, and
  // the signal that ended the helper (0 when none did: it exited, broke a
  // rule, or the page failed alone). Comes just before events->process_gone
  // (not for a page already destroyed).
  void (*failed)(void* data, int64_t area, const char* why,
                 int signal) = nullptr;
  // The web process of `area`'s page ended, its helper goes on: why, as
  // WebKit's WebKitWebProcessTerminationReason, or -1 when the helper gave
  // none. Comes just before events->process_gone, as often as the helper
  // says so.
  void (*web_process_ended)(void* data, int64_t area, int reason) = nullptr;
  // No helper runs on `storage_dir` any more: the last one has exited (or
  // never started) and none is attached. Until then an in-app WebKit view
  // must not be made on it (two WebKit processes on one directory would
  // corrupt it). Not called for a helper stopped by remote_engine_free.
  void (*released)(void* data, const char* storage_dir) = nullptr;
};

// One engine at a time (the table's functions have no engine argument):
// null while another exists. `compositor` must outlive it.
RemoteEngine* remote_engine_new(oc::Compositor* compositor,
                                const std::string& helper_path,
                                const std::string& library_path);
// The table; create() ignores `overlay`; its error says why.
const OcWebApi* remote_engine_api(RemoteEngine* engine);
void remote_engine_set_hooks(RemoteEngine* engine,
                             const RemoteEngineHooks& hooks);
// Whether a helper is attached to `storage_dir`, or one of its old ones
// hasn't been reaped yet (hooks.released comes once neither is so).
bool remote_engine_dir_busy(RemoteEngine* engine,
                            const std::string& storage_dir);
// The process ids of every helper that runs and hasn't been reaped:
// attached or closing (for an embedder that waits for them at quit).
std::vector<int> remote_engine_helper_pids(RemoteEngine* engine);
// Stops every helper (SIGTERM, then SIGKILL 2 s later for one still
// running, reaped on this main context; never waits) and frees the engine.
// Pages still open get no more events (snapshots and notes they wait for
// are answered with nothing), and their handles are freed.
// Never call it from inside one of the engine's callbacks (a page's events,
// the hooks, a snapshot's or a note's done): the engine is still using what
// it frees when the callback returns. Free it from the main loop instead,
// e.g. from an idle source.
void remote_engine_free(RemoteEngine* engine);
