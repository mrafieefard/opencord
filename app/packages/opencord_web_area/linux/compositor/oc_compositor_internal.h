// Internal state of oc::Compositor, shared by its source files:
//   oc_compositor.cc  clients, limits, surfaces, xdg-shell, areas, frames
//   oc_shm.cc         our own wl_shm (pools capped, pixels read with pread)
//   oc_seat.cc        seat, input, keymap, clipboard, text input
#pragma once

#include <glib.h>
#include <wayland-server.h>
#include <xkbcommon/xkbcommon.h>

#include <map>
#include <set>
#include <string>
#include <vector>

#include "oc_compositor.h"

#define OC_LOG(...) g_message("[compositor] " __VA_ARGS__)

namespace oc {

using Impl = Compositor::Impl;

// Caps that aren't part of Limits: they only stop runaway clients.
constexpr int kMaxObjectsPerClient = 4096;
constexpr size_t kMaxFrameCallbacks = 64;  // per surface, pending or not
constexpr int kMaxCoordinate = 1 << 20;    // any position or size
constexpr int kMaxBufferScale = 8;
constexpr size_t kMaxSelectionBytes = 1 << 20;
constexpr size_t kMaxMimeTypes = 32;
constexpr int kMaxTransfers = 8;  // clipboard pipes at once
constexpr int kMaxCursorPixels = 512 * 512;
constexpr int kMaxAreaSize = 16384;

enum class Role { None, Toplevel, Popup, Cursor, Subsurface };

struct ClientState {
  Impl* c = nullptr;
  int id = 0;
  wl_client* client = nullptr;
  wl_listener destroy_listener;
  wl_listener created_listener;
  bool gone = false;
  bool removed_by_host = false;
  int surfaces = 0, popups = 0, objects = 0;
  std::vector<wl_resource*> outputs, pointers, keyboards, data_devices,
      text_inputs;
};

struct Positioner {
  int w = 0, h = 0;
  int ax = 0, ay = 0, aw = 0, ah = 0;
  bool has_size = false, has_anchor_rect = false;
  uint32_t anchor = 0, gravity = 0, constraint = 0;
  int ox = 0, oy = 0;
};

struct Surface {
  Impl* c = nullptr;
  ClientState* owner = nullptr;
  wl_resource* resource = nullptr;
  wl_resource* xdg_surface = nullptr;
  wl_resource* role_resource = nullptr;  // xdg_toplevel / xdg_popup
  Role role = Role::None;
  uint32_t view = 0;
  // The area: a toplevel's from its app_id, a popup's from its parent.
  int64_t area = -1;
  bool bound = false;     // holds `area`
  bool rejected = false;  // never reported (no area, or a popup of one)
  bool mapped = false;
  bool configured = false;      // the client acked a configure
  bool initial_commit = false;  // the first commit after the role was given
  // pending state
  wl_resource* pending_buffer = nullptr;
  wl_listener pending_buffer_listener;
  bool pending_listening = false;
  bool pending_attach = false;
  int pending_scale = 1;
  std::vector<wl_resource*> pending_frames;
  bool pending_geometry = false;
  int pgx = 0, pgy = 0, pgw = 0, pgh = 0;
  // current state
  int scale = 1;
  int buf_w = 0, buf_h = 0;  // pixels
  int gx = 0, gy = 0, gw = 0, gh = 0;
  bool has_geometry = false;
  std::vector<wl_resource*> frames;  // waiting for done
  // The newest buffer committed while the last frame wasn't presented: read
  // when it is, so copies follow the embedder's pace, not the client's.
  wl_resource* deferred = nullptr;
  wl_listener deferred_listener;
  bool deferred_listening = false;
  bool awaiting_present = false;
  int64_t awaiting_since = 0;
  // popups
  Surface* parent = nullptr;
  Positioner positioner;
  int px = 0, py = 0;  // geometry origin relative to the parent's
  int pw = 0, ph = 0;  // configured size
  bool grab = false;
  bool dismissed = false;    // being closed by DismissPopups
  bool escape_sent = false;  // popup_done still to follow
  // cursor
  int hot_x = 0, hot_y = 0;
};

struct Area {
  int w = 0, h = 0, scale = 1;
  bool sized = false;
  Surface* toplevel = nullptr;
};

struct Transfer;  // a clipboard pipe (oc_seat.cc)

struct Compositor::Impl {
  Options options;
  Callbacks cb;
  GMainContext* context = nullptr;
  wl_display* display = nullptr;
  wl_event_loop* loop = nullptr;
  GSource* loop_source = nullptr;
  GSource* tick_source = nullptr;
  GSource* reap_source = nullptr;
  GSource* dismiss_source = nullptr;
  GSource* destroy_source = nullptr;  // runs to_destroy outside dispatch
  bool dying = false;
  bool dispatching = false;

  std::map<int, ClientState*> clients;  // connected
  std::vector<ClientState*> dead;       // disconnected, reaped on idle
  std::vector<int> to_destroy;          // destroyed on idle or after dispatch
  int next_client_id = 1;

  std::vector<Surface*> surfaces;
  std::vector<Surface*> stack;  // mapped views, bottom first
  std::map<int64_t, Area> areas;
  uint32_t next_view = 1;
  int output_scale = 1;
  int output_w = 1, output_h = 1, output_sent_scale = 1;  // last sent

  // seat
  Surface* pointer_focus = nullptr;
  int64_t pointer_area = -1;
  bool pointer_in = false;
  double px = 0, py = 0;
  int buttons_down = 0;
  int64_t focus_area = -1;
  bool has_focus_area = false;
  Surface* keyboard_focus = nullptr;
  xkb_context* xkb = nullptr;
  xkb_keymap* keymap = nullptr;
  xkb_state* xkb_state_ = nullptr;
  int keymap_fd = -1;
  size_t keymap_size = 0;
  std::set<uint32_t> keys_down;
  Surface* cursor_surface = nullptr;
  // clipboard
  wl_resource* client_selection = nullptr;  // the focused page's source
  std::string host_selection;
  bool has_host_selection = false;
  std::vector<Transfer*> transfers;
};

// oc_compositor.cc
ClientState* ClientOfResource(wl_resource* r);  // from its user data
void Flush(Impl* c);
void KillClient(ClientState* cs, const char* why);
void ResourceDestroy(wl_client*, wl_resource* r);
void RemoveFrom(std::vector<wl_resource*>& list, wl_resource* r);
uint32_t NowMs();
void BufferOrigin(Surface* s, int* x, int* y);  // in its area
int LogicalW(Surface* s);
int LogicalH(Surface* s);
bool Callable(Impl* c);  // callbacks allowed (not dying)

// oc_shm.cc
struct ShmBuffer {
  int width = 0, height = 0, stride = 0;
  int64_t offset = 0;
  uint32_t format = 0;
  struct Pool* pool = nullptr;  // shared, ref-counted
};
void CreateShmGlobal(Impl* c);
ShmBuffer* ShmBufferFrom(wl_resource* buffer);  // null if not ours
// RGBA, width*4 a row. False if the client's file can't supply it.
bool ReadShmPixels(const ShmBuffer& b, std::vector<uint8_t>* rgba);

// oc_seat.cc
void CreateSeatGlobals(Impl* c);
bool InitKeymap(Impl* c);
void FreeSeat(Impl* c);
void UpdateKeyboardFocus(Impl* c);
void RefreshPointer(Impl* c);             // hit-test again after map/unmap
void ForgetSurface(Impl* c, Surface* s);  // it's going: drop focus on it
void CursorCommit(Impl* c, Surface* s, wl_resource* buffer);
void SetCursorRole(wl_resource* pointer, Surface* s, int hot_x, int hot_y);
Surface* TopGrabPopup(Impl* c, int64_t area);
void DismissPopups(Impl* c, int64_t area);
void SendOutput(Impl* c, wl_resource* output);

}  // namespace oc
