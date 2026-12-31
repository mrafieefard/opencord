// Internal state of oc::Compositor, shared by its source files:
//   oc_compositor.cc  clients, limits, surfaces, output, the public calls
//   oc_xdg_shell.cc   xdg-shell, areas, popup placement
//   oc_frames.cc      copies to the embedder, held buffers, pacing
//   oc_shm.cc         our own wl_shm (pools capped, pixels read with pread)
//   oc_dmabuf.cc      zwp_linux_dmabuf_v1: GPU buffers, checked
//   oc_gpu.cc         the render node, its formats, the read-back worker
//   oc_seat.cc        seat, input, keymap, clipboard, text input
#pragma once

#include <glib.h>
#include <wayland-server.h>
#include <xkbcommon/xkbcommon.h>

#include <map>
#include <memory>
#include <set>
#include <string>
#include <vector>

#include "oc_compositor.h"
#include "oc_gpu.h"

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
// Logical pixels a window may add to each side of what it was given: GTK 3
// adds none to a page, and a menu's shadow (6 in GTK's own theme; others
// have wider ones) to a popup.
constexpr int kWindowMargin = 64;

// How much of something was used in the current second.
struct Rate {
  int64_t start = 0;  // g_get_monotonic_time() the second began
  int64_t used = 0;
};

enum class Role { None, Toplevel, Popup, Cursor, Subsurface };

// A client's buffer the compositor keeps (being read back, or shown by the
// embedder), forgotten if the client destroys it. Standard layout, for
// wl_container_of.
struct BufferRef {
  wl_resource* buffer = nullptr;
  wl_listener listener;
  bool listening = false;
};
void RefSet(BufferRef* ref, wl_resource* buffer);  // forgets the old one
wl_resource* RefTake(BufferRef* ref);              // forgets it, returns it
void RefRelease(BufferRef* ref);                   // releases it, forgets it

struct ClientState {
  Impl* c = nullptr;
  int id = 0;
  wl_client* client = nullptr;  // null once libwayland is destroying it
  wl_listener destroy_listener;
  wl_listener created_listener;
  bool gone = false;
  bool removed_by_host = false;
  int surfaces = 0, popups = 0, objects = 0;
  int pools = 0;      // live Pools (each holds the client's fd)
  int buffers = 0;    // live wl_buffers (shared memory and dmabuf)
  int dmabuf_fds = 0;  // held by its dmabuf buffers and unused params
  int gpu_resets = 0;  // GPU resets in a row during its read-backs
  Rate copy_bytes;    // cost of the copies this second (ShmCopyCost)
  Rate copies, maps;  // of all its surfaces, this second
  // A vector, not a set: ClientState must stay standard-layout for
  // wl_container_of.
  std::vector<int64_t> expected_areas;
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
  bool bound = false;  // holds `area`
  // The area its app_id asked for, bound once the host sized and expects it.
  bool wants_area = false;
  int64_t wanted_area = 0;
  bool rejected = false;  // never (again) reported: no area, or popup_done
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
  // The newest buffer not copied yet: committed while the last frame wasn't
  // presented, or past a copy limit. Copied when that ends, so copies follow
  // the embedder's pace and the limits, never the client's.
  wl_resource* held = nullptr;
  wl_listener held_listener;
  bool held_listening = false;
  // A frame was given to the embedder and not presented yet, or a buffer is
  // being read back (read_job): nothing newer is copied or read back.
  bool awaiting_present = false;
  int64_t awaiting_since = 0;
  // The read-back in flight (0: none) and its buffer, released when it is
  // done. Cleared on unmap: a result for a job no surface waits for is
  // dropped, so a view mapped again never gets an old frame.
  uint64_t read_job = 0;
  BufferRef reading;
  // dmabufs the embedder imports: the one it shows, and the one it showed
  // before, released once the frame after it is presented.
  BufferRef displayed, retiring;
  // Kept across unmaps: they pace a surface mapped again and again.
  Rate copies, maps;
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
  // The most pixels a buffer for it could need at any size and scale it was
  // given: a client may still send one it drew for the size before.
  int64_t most_pixels = 0;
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
  GSource* flush_source = nullptr;    // sends events out (Flush)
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
  // The buttons held on a page, by area, and the surface they were pressed
  // on: it has the pointer until the last is up, while the pointer is that
  // area's. Forgotten with the surface, whose release may never come.
  struct Hold {
    Surface* surface = nullptr;
    std::set<uint32_t> buttons;
  };
  std::map<int64_t, Hold> holds;
  // Two fingers scrolling the page under the pointer: for each axis (as
  // wl_pointer numbers them), whether they moved it, and the part of a
  // pixel not sent yet.
  struct FingerAxis {
    bool moved = false;
    double rest = 0;
  } finger[2];
  int64_t focus_area = -1;
  bool has_focus_area = false;
  Surface* keyboard_focus = nullptr;
  xkb_context* xkb = nullptr;
  xkb_keymap* keymap = nullptr;
  xkb_state* xkb_state_ = nullptr;
  int keymap_fd = -1;
  size_t keymap_size = 0;
  std::set<uint32_t> keys_down;
  // The host's key repeat (set_repeat_info), told to every keyboard.
  int32_t repeat_rate = 25;
  int32_t repeat_delay = 600;
  Surface* cursor_surface = nullptr;
  // clipboard
  wl_resource* client_selection = nullptr;  // the focused page's source
  // The host's text, shared by every offer made of it (null = empty).
  std::shared_ptr<const std::string> host_selection;
  // Bumped whenever offers are made: only the newest ones may be read.
  uint64_t offer_serial = 0;
  std::vector<Transfer*> transfers;

  // GPU buffers (oc_dmabuf.cc): null when zwp_linux_dmabuf_v1 isn't offered,
  // and `gpu_why` says why.
  std::unique_ptr<Gpu> gpu;
  std::string gpu_why;
  GSource* gpu_source = nullptr;  // read-back results (Gpu::wake_fd)
  int format_table_fd = -1;       // sealed memfd of GpuFormat entries
  size_t format_table_size = 0;
  Rate copy_bytes;  // every client's copies this second
};

// oc_compositor.cc
ClientState* ClientOfResource(wl_resource* r);  // from its user data
void Flush(Impl* c);
void KillClient(ClientState* cs, const char* why);
int64_t BufferPixelLimit(const ClientState* cs);  // width * height of one
void ResourceDestroy(wl_client*, wl_resource* r);
void RemoveFrom(std::vector<wl_resource*>& list, wl_resource* r);
uint32_t NowMs();
bool InRange(int64_t v);  // within ±kMaxCoordinate
// A global's bind (`data` is the Impl): the resource's user data is the
// client's state. Null (and the client told) on failure.
wl_resource* BindResource(wl_client* client,
                          void* data,
                          const wl_interface* interface,
                          uint32_t version,
                          uint32_t id,
                          const void* impl);
// A surface whose client is still connected (not being destroyed).
bool Alive(const Surface* s);
void GeometryOrigin(Surface* s, int* x, int* y);  // in its area
void BufferOrigin(Surface* s, int* x, int* y);    // in its area
int LogicalW(Surface* s);
int LogicalH(Surface* s);
void ReportMove(Impl* c, Surface* s);
void Unmap(Impl* c, Surface* s);
bool Callable(Impl* c);  // callbacks allowed (not dying)

// oc_xdg_shell.cc
void CreateXdgShellGlobal(Impl* c);
void SendConfigure(Impl* c, Surface* s);
void Unbind(Impl* c, Surface* s);
bool Admit(Impl* c, Surface* s);      // a toplevel's first buffer: has an area?
void PopupDone(Impl* c, Surface* s);  // closes it; never reported again
Surface* TopGrabPopup(Impl* c, int64_t area);
// set_size or expect_area named `area`: a toplevel waiting for it binds now.
void RetryBindings(Impl* c, int64_t area);

// oc_frames.cc
// Shows the role's newly committed `buffer` (shared memory or dmabuf): maps
// the view if needed and copies it (or gives it to the embedder, or reads it
// back), or holds it until the present or the limits allow.
void ShowCommit(Impl* c, Surface* s, wl_resource* buffer);
void CursorCommit(Impl* c, Surface* s, wl_resource* buffer);  // cursor role
void DropHeld(Surface* s);  // releases the held buffer, if any
void EnsureTick(Impl* c);
void ViewPresented(Impl* c, int64_t area, uint32_t view);
// Read-backs done (Gpu::wake_fd readable): their frames, on this context.
void ReadBacksDone(Impl* c);
// Releases what the view keeps: the read-back in flight, the dmabufs shown.
void ForgetFrames(Surface* s);

// oc_shm.cc
struct ShmBuffer {
  int width = 0, height = 0, stride = 0;
  int64_t offset = 0;
  uint32_t format = 0;
  struct Pool* pool = nullptr;  // shared, ref-counted
  ClientState* owner = nullptr;
};
void CreateShmGlobal(Impl* c);
ShmBuffer* ShmBufferFrom(wl_resource* buffer);  // null if not ours
// What a copy of `b` costs, in bytes: those it reads, and at least 4 KiB a
// row for rows read one by one.
int64_t ShmCopyCost(const ShmBuffer& b);
// RGBA, width*4 a row; reads width*4 bytes a row, whatever the stride.
// False if the client's file can't supply them.
bool ReadShmPixels(const ShmBuffer& b, std::vector<uint8_t>* rgba);

// oc_dmabuf.cc
struct DmabufBuffer {
  std::shared_ptr<Dmabuf> dmabuf;
  ClientState* owner = nullptr;
  int fds = 0;  // counted in owner->dmabuf_fds
};
// Offers zwp_linux_dmabuf_v1 if Options allow and the render node works;
// otherwise sets c->gpu_why.
void CreateDmabufGlobal(Impl* c);
void FreeDmabuf(Impl* c);                             // after the clients
DmabufBuffer* DmabufBufferFrom(wl_resource* buffer);  // null if not ours

// oc_seat.cc
void CreateSeatGlobals(Impl* c);
bool InitKeymap(Impl* c);
void FreeSeat(Impl* c);
void UpdateKeyboardFocus(Impl* c);
void RefreshPointer(Impl* c);                 // hit-test again after map/unmap
void ForgetSurface(Impl* c, Surface* s);      // it's going: drop focus on it
void ForgetClient(Impl* c, ClientState* cs);  // it's being destroyed
void SetCursorRole(wl_resource* pointer, Surface* s, int hot_x, int hot_y);
// The cursor image from `shm` (null: hidden), if `s` is still the cursor
// of the page under the pointer.
void ApplyCursor(Impl* c, Surface* s, const ShmBuffer* shm);
bool CursorWanted(Impl* c, Surface* s);
void DismissPopups(Impl* c, int64_t area);
void SendOutput(Impl* c, wl_resource* output);

}  // namespace oc
