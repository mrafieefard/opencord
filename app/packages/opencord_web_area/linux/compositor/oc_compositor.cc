// The plugin pages' compositor: clients, limits, surfaces, xdg-shell, areas
// and frames. See oc_compositor.h; started from the trial's
// spike_compositor.cc (docs/superpowers/specs/
// 2026-12-11-compositor-trial-findings.md).
//
// Globals, a fixed allow-list: wl_compositor 4, wl_subcompositor 1 (role
// only), wl_shm 1 (ours, oc_shm.cc), wl_output 3, wl_seat 5,
// wl_data_device_manager 3 (selection only), xdg_wm_base 3,
// zwp_text_input_manager_v3 1 (oc_seat.cc).
#include <glib-unix.h>
#include <sys/socket.h>
#include <unistd.h>

#include <algorithm>
#include <cinttypes>
#include <cstring>

#include "oc_compositor_internal.h"
#include "xdg-shell-server-protocol.h"

namespace oc {

Dmabuf::~Dmabuf() {
  for (int fd : fds)
    if (fd >= 0)
      close(fd);
}

// ---------------------------------------------------------------------------
// Shared helpers

uint32_t NowMs() {
  return (uint32_t)(g_get_monotonic_time() / 1000);
}

void Flush(Impl* c) {
  if (c->display)
    wl_display_flush_clients(c->display);
}

bool Callable(Impl* c) {
  return !c->dying;
}

void ResourceDestroy(wl_client*, wl_resource* r) {
  wl_resource_destroy(r);
}

void RemoveFrom(std::vector<wl_resource*>& list, wl_resource* r) {
  list.erase(std::remove(list.begin(), list.end(), r), list.end());
}

ClientState* ClientOfResource(wl_resource* r) {
  return static_cast<ClientState*>(wl_resource_get_user_data(r));
}

static void ScheduleDestroy(Impl* c, int client_id);

void KillClient(ClientState* cs, const char* why) {
  if (!cs->client)
    return;
  OC_LOG("client %d disconnected: %s", cs->id, why);
  // Inside its dispatch libwayland drops the client once the request
  // returns; outside it (a deferred frame), it is dropped on idle.
  wl_client_post_implementation_error(cs->client, "%s", why);
  if (!cs->c->dispatching)
    ScheduleDestroy(cs->c, cs->id);
}

static Surface* FromResource(wl_resource* r) {
  return static_cast<Surface*>(wl_resource_get_user_data(r));
}

static bool InRange(int64_t v) {
  return v >= -kMaxCoordinate && v <= kMaxCoordinate;
}

static ClientState* Lookup(Impl* c, wl_client* client) {
  for (auto& [id, cs] : c->clients)
    if (cs->client == client)
      return cs;
  return nullptr;
}

// A global's bind: the resource's user data is the client's state.
static wl_resource* BindResource(wl_client* client,
                                 void* data,
                                 const wl_interface* interface,
                                 uint32_t version,
                                 uint32_t id,
                                 const void* impl) {
  auto* c = static_cast<Impl*>(data);
  ClientState* cs = Lookup(c, client);
  if (!cs) {
    wl_client_post_implementation_error(client, "unknown client");
    return nullptr;
  }
  wl_resource* r = wl_resource_create(client, interface, version, id);
  if (!r) {
    wl_client_post_no_memory(client);
    return nullptr;
  }
  wl_resource_set_implementation(r, impl, cs, nullptr);
  return r;
}

// ---------------------------------------------------------------------------
// Geometry: everything in the area's logical pixels, where (0,0) is the
// toplevel's window-geometry origin.

static void GeometryOrigin(Surface* s, int* x, int* y) {
  if (s->role == Role::Popup && s->parent) {
    int ppx, ppy;
    GeometryOrigin(s->parent, &ppx, &ppy);
    *x = ppx + s->px;
    *y = ppy + s->py;
  } else if (s->role == Role::Popup) {
    *x = s->px;
    *y = s->py;
  } else {
    *x = 0;
    *y = 0;
  }
}

void BufferOrigin(Surface* s, int* x, int* y) {
  GeometryOrigin(s, x, y);
  if (s->has_geometry) {
    *x -= s->gx;
    *y -= s->gy;
  }
}

int LogicalW(Surface* s) {
  return s->buf_w / std::max(1, s->scale);
}
int LogicalH(Surface* s) {
  return s->buf_h / std::max(1, s->scale);
}

static void ReportMove(Impl* c, Surface* s) {
  if (!s->mapped || !Callable(c) || !c->cb.view_moved)
    return;
  ViewRect buffer, geometry;
  BufferOrigin(s, &buffer.x, &buffer.y);
  buffer.width = LogicalW(s);
  buffer.height = LogicalH(s);
  GeometryOrigin(s, &geometry.x, &geometry.y);
  geometry.width = s->has_geometry ? s->gw : buffer.width;
  geometry.height = s->has_geometry ? s->gh : buffer.height;
  c->cb.view_moved(c->cb.data, s->area, s->view, buffer, geometry);
}

// xdg_positioner math, then flip, slide and resize inside the area. Whatever
// the client asks, the popup is then clamped into the area: it never leaves
// [0,w]×[0,h] (a popup outside would get no pointer events there).
static void PlacePopup(Impl* c, Surface* s) {
  const Positioner& p = s->positioner;
  auto anchor_x = [&](uint32_t a) -> int64_t {
    if (a == XDG_POSITIONER_ANCHOR_LEFT ||
        a == XDG_POSITIONER_ANCHOR_TOP_LEFT ||
        a == XDG_POSITIONER_ANCHOR_BOTTOM_LEFT)
      return p.ax;
    if (a == XDG_POSITIONER_ANCHOR_RIGHT ||
        a == XDG_POSITIONER_ANCHOR_TOP_RIGHT ||
        a == XDG_POSITIONER_ANCHOR_BOTTOM_RIGHT)
      return (int64_t)p.ax + p.aw;
    return p.ax + p.aw / 2;
  };
  auto anchor_y = [&](uint32_t a) -> int64_t {
    if (a == XDG_POSITIONER_ANCHOR_TOP || a == XDG_POSITIONER_ANCHOR_TOP_LEFT ||
        a == XDG_POSITIONER_ANCHOR_TOP_RIGHT)
      return p.ay;
    if (a == XDG_POSITIONER_ANCHOR_BOTTOM ||
        a == XDG_POSITIONER_ANCHOR_BOTTOM_LEFT ||
        a == XDG_POSITIONER_ANCHOR_BOTTOM_RIGHT)
      return (int64_t)p.ay + p.ah;
    return p.ay + p.ah / 2;
  };
  auto grav_x = [&](uint32_t g, int64_t ax, int64_t w) -> int64_t {
    if (g == XDG_POSITIONER_GRAVITY_LEFT ||
        g == XDG_POSITIONER_GRAVITY_TOP_LEFT ||
        g == XDG_POSITIONER_GRAVITY_BOTTOM_LEFT)
      return ax - w;
    if (g == XDG_POSITIONER_GRAVITY_RIGHT ||
        g == XDG_POSITIONER_GRAVITY_TOP_RIGHT ||
        g == XDG_POSITIONER_GRAVITY_BOTTOM_RIGHT)
      return ax;
    return ax - w / 2;
  };
  auto grav_y = [&](uint32_t g, int64_t ay, int64_t h) -> int64_t {
    if (g == XDG_POSITIONER_GRAVITY_TOP ||
        g == XDG_POSITIONER_GRAVITY_TOP_LEFT ||
        g == XDG_POSITIONER_GRAVITY_TOP_RIGHT)
      return ay - h;
    if (g == XDG_POSITIONER_GRAVITY_BOTTOM ||
        g == XDG_POSITIONER_GRAVITY_BOTTOM_LEFT ||
        g == XDG_POSITIONER_GRAVITY_BOTTOM_RIGHT)
      return ay;
    return ay - h / 2;
  };
  auto flip_x = [](uint32_t v) -> uint32_t {
    switch (v) {
      case 3:
        return 4;
      case 4:
        return 3;
      case 5:
        return 7;
      case 7:
        return 5;
      case 6:
        return 8;
      case 8:
        return 6;
      default:
        return v;
    }
  };
  auto flip_y = [](uint32_t v) -> uint32_t {
    switch (v) {
      case 1:
        return 2;
      case 2:
        return 1;
      case 5:
        return 6;
      case 6:
        return 5;
      case 7:
        return 8;
      case 8:
        return 7;
      default:
        return v;
    }
  };
  int parent_x = 0, parent_y = 0;
  if (s->parent)
    GeometryOrigin(s->parent, &parent_x, &parent_y);
  int64_t w = p.w, h = p.h;
  // In area coordinates from here on.
  int64_t x = parent_x + grav_x(p.gravity, anchor_x(p.anchor), w) + p.ox;
  int64_t y = parent_y + grav_y(p.gravity, anchor_y(p.anchor), h) + p.oy;
  auto it = c->areas.find(s->area);
  if (it != c->areas.end() && it->second.sized) {
    const int64_t W = it->second.w, H = it->second.h;
    if ((p.constraint & XDG_POSITIONER_CONSTRAINT_ADJUSTMENT_FLIP_X) &&
        (x < 0 || x + w > W)) {
      int64_t fx = parent_x +
                   grav_x(flip_x(p.gravity), anchor_x(flip_x(p.anchor)), w) -
                   p.ox;
      if (fx >= 0 && fx + w <= W)
        x = fx;
    }
    if ((p.constraint & XDG_POSITIONER_CONSTRAINT_ADJUSTMENT_FLIP_Y) &&
        (y < 0 || y + h > H)) {
      int64_t fy = parent_y +
                   grav_y(flip_y(p.gravity), anchor_y(flip_y(p.anchor)), h) -
                   p.oy;
      if (fy >= 0 && fy + h <= H)
        y = fy;
    }
    // Slide, and shrink what is larger than the area, whether the client
    // allowed it or not.
    w = std::min(w, W);
    h = std::min(h, H);
    x = std::max<int64_t>(0, std::min(x, W - w));
    y = std::max<int64_t>(0, std::min(y, H - h));
  }
  s->px = (int)(x - parent_x);
  s->py = (int)(y - parent_y);
  s->pw = (int)std::max<int64_t>(1, w);
  s->ph = (int)std::max<int64_t>(1, h);
}

// ---------------------------------------------------------------------------
// Areas

static bool ParseArea(const char* app_id, int64_t* area) {
  static const char kPrefix[] = "opencord-area-";
  const size_t n = sizeof(kPrefix) - 1;
  if (strncmp(app_id, kPrefix, n) != 0)
    return false;
  const char* digits = app_id + n;
  size_t len = strlen(digits);
  if (len == 0 || len > 18)
    return false;  // fits int64
  if (len > 1 && digits[0] == '0')
    return false;
  for (size_t i = 0; i < len; i++)
    if (digits[i] < '0' || digits[i] > '9')
      return false;
  *area = g_ascii_strtoll(digits, nullptr, 10);
  return true;
}

static void SendConfigure(Impl* c, Surface* s);

static void Unbind(Impl* c, Surface* s) {
  if (!s->bound)
    return;
  auto it = c->areas.find(s->area);
  if (it != c->areas.end() && it->second.toplevel == s) {
    it->second.toplevel = nullptr;
    if (!it->second.sized)
      c->areas.erase(it);
  }
  s->bound = false;
}

// ---------------------------------------------------------------------------
// Frames to the embedder

static void ReleaseBuffer(wl_resource* buffer) {
  if (buffer)
    wl_buffer_send_release(buffer);
}

static void EnsureTick(Impl* c);

// Copies the buffer's pixels into a frame and releases it. False (and the
// client disconnected) if the client's memory can't supply them.
static bool Deliver(Impl* c,
                    Surface* s,
                    wl_resource* buffer,
                    const ShmBuffer& shm) {
  auto frame = std::make_shared<Frame>();
  frame->area = s->area;
  frame->view = s->view;
  frame->scale = s->scale;
  frame->kind = "shm";
  frame->width = shm.width;
  frame->height = shm.height;
  frame->committed_at = g_get_monotonic_time();
  if (!ReadShmPixels(shm, &frame->pixels)) {
    KillClient(s->owner, "a buffer outside its pool's memory");
    return false;
  }
  frame->has_pixels = true;
  ReleaseBuffer(buffer);  // copied: the client may reuse it now
  s->awaiting_present = true;
  s->awaiting_since = g_get_monotonic_time();
  if (Callable(c) && c->cb.frame)
    c->cb.frame(c->cb.data, frame);
  return true;
}

static void SendFrameDone(Surface* s) {
  uint32_t t = NowMs();
  std::vector<wl_resource*> frames;
  frames.swap(s->frames);
  for (wl_resource* cb : frames) {
    wl_resource_set_user_data(cb, nullptr);
    wl_callback_send_done(cb, t);
    wl_resource_destroy(cb);
  }
}

static void StopDeferred(Surface* s) {
  if (s->deferred_listening) {
    wl_list_remove(&s->deferred_listener.link);
    s->deferred_listening = false;
  }
  s->deferred = nullptr;
}

static void DropDeferred(Surface* s) {
  wl_resource* b = s->deferred;
  StopDeferred(s);
  ReleaseBuffer(b);
}

static void DeferredGone(wl_listener* listener, void*) {
  Surface* s = wl_container_of(listener, s, deferred_listener);
  wl_list_remove(&listener->link);
  s->deferred_listening = false;
  s->deferred = nullptr;
}

static void Defer(Surface* s, wl_resource* buffer) {
  DropDeferred(s);
  s->deferred = buffer;
  s->deferred_listener.notify = DeferredGone;
  wl_resource_add_destroy_listener(buffer, &s->deferred_listener);
  s->deferred_listening = true;
}

// Shows `buffer` (one of ours, checked at commit): its size, its place,
// its pixels.
static bool Present(Impl* c, Surface* s, wl_resource* buffer) {
  ShmBuffer* shm = ShmBufferFrom(buffer);
  if (!shm)
    return false;
  s->buf_w = shm->width;
  s->buf_h = shm->height;
  ReportMove(c, s);
  return Deliver(c, s, buffer, *shm);
}

static gboolean Tick(gpointer data) {
  auto* c = static_cast<Impl*>(data);
  gint64 now = g_get_monotonic_time();
  bool waiting = false;
  for (Surface* s : c->surfaces) {
    if (s->frames.empty())
      continue;
    // Not presented within 100 ms (a hidden view, a slow texture): don't
    // stall the client forever.
    if (!s->awaiting_present || now - s->awaiting_since > 100000) {
      s->awaiting_present = false;
      SendFrameDone(s);
    } else {
      waiting = true;
    }
  }
  Flush(c);
  if (waiting)
    return G_SOURCE_CONTINUE;
  g_source_unref(c->tick_source);
  c->tick_source = nullptr;
  return G_SOURCE_REMOVE;
}

// Frame callbacks go out on a 16 ms tick (a stand-in for vsync), running
// only while some are waiting.
static void EnsureTick(Impl* c) {
  if (c->tick_source || c->dying)
    return;
  c->tick_source = g_timeout_source_new(16);
  g_source_set_callback(c->tick_source, Tick, c, nullptr);
  g_source_attach(c->tick_source, c->context);
}

// ---------------------------------------------------------------------------
// Output

void SendOutput(Impl* c, wl_resource* r) {
  const int w = c->output_w, h = c->output_h;
  wl_output_send_geometry(r, 0, 0, 0, 0, WL_OUTPUT_SUBPIXEL_UNKNOWN, "opencord",
                          "web-area", WL_OUTPUT_TRANSFORM_NORMAL);
  wl_output_send_mode(r, WL_OUTPUT_MODE_CURRENT | WL_OUTPUT_MODE_PREFERRED,
                      w * c->output_scale, h * c->output_scale, 60000);
  if (wl_resource_get_version(r) >= 2) {
    wl_output_send_scale(r, c->output_scale);
    wl_output_send_done(r);
  }
}

// Sends the output again to every client when what it says has changed.
static void UpdateOutputs(Impl* c) {
  int w = 1, h = 1;
  for (auto& [area, a] : c->areas) {
    w = std::max(w, a.w);
    h = std::max(h, a.h);
  }
  if (w == c->output_w && h == c->output_h &&
      c->output_scale == c->output_sent_scale)
    return;
  c->output_w = w;
  c->output_h = h;
  c->output_sent_scale = c->output_scale;
  for (auto& [id, cs] : c->clients)
    for (wl_resource* o : cs->outputs)
      SendOutput(c, o);
}

static void OutputUnlink(wl_resource* r) {
  RemoveFrom(ClientOfResource(r)->outputs, r);
}
static const struct wl_output_interface kOutputImpl = {ResourceDestroy};

static void BindOutput(wl_client* client,
                       void* data,
                       uint32_t version,
                       uint32_t id) {
  wl_resource* r = BindResource(client, data, &wl_output_interface, version, id,
                                &kOutputImpl);
  if (!r)
    return;
  wl_resource_set_destructor(r, OutputUnlink);
  ClientOfResource(r)->outputs.push_back(r);
  SendOutput(static_cast<Impl*>(data), r);
}

// ---------------------------------------------------------------------------
// Popups and unmapping

static void Unmap(Impl* c, Surface* s) {
  ForgetSurface(c, s);
  DropDeferred(s);
  if (s->mapped) {
    s->mapped = false;
    c->stack.erase(std::remove(c->stack.begin(), c->stack.end(), s),
                   c->stack.end());
    if (Callable(c) && c->cb.view_removed)
      c->cb.view_removed(c->cb.data, s->area, s->view);
  }
  s->awaiting_present = false;
  // Popups on it are done (their parent's place is gone).
  for (Surface* other : c->surfaces)
    if (other->parent == s && other->role_resource) {
      xdg_popup_send_popup_done(other->role_resource);
      other->parent = nullptr;
    }
  RefreshPointer(c);
  UpdateKeyboardFocus(c);
}

Surface* TopGrabPopup(Impl* c, int64_t area) {
  for (auto it = c->stack.rbegin(); it != c->stack.rend(); ++it)
    if ((*it)->role == Role::Popup && (*it)->grab && !(*it)->dismissed &&
        (*it)->area == area)
      return *it;
  return nullptr;
}

// ---------------------------------------------------------------------------
// xdg-shell

static void SendConfigure(Impl* c, Surface* s) {
  if (!s->xdg_surface || !s->role_resource)
    return;
  if (s->role == Role::Toplevel) {
    int w = 0, h = 0;  // unknown area: the client chooses
    if (s->bound) {
      const Area& a = c->areas[s->area];
      if (a.sized) {
        w = a.w;
        h = a.h;
      }
    }
    wl_array states;
    wl_array_init(&states);
    // Fullscreen (as Telegram's compositor does): no client-side shadow or
    // decorations, and the size is exact.
    for (uint32_t st :
         {XDG_TOPLEVEL_STATE_ACTIVATED, XDG_TOPLEVEL_STATE_FULLSCREEN}) {
      void* slot = wl_array_add(&states, sizeof(uint32_t));
      if (slot)
        *static_cast<uint32_t*>(slot) = st;
    }
    xdg_toplevel_send_configure(s->role_resource, w, h, &states);
    wl_array_release(&states);
  } else if (s->role == Role::Popup) {
    PlacePopup(c, s);
    xdg_popup_send_configure(s->role_resource, s->px, s->py, s->pw, s->ph);
  }
  xdg_surface_send_configure(s->xdg_surface,
                             wl_display_next_serial(c->display));
}

// positioner
static Positioner* Pos(wl_resource* r) {
  return static_cast<Positioner*>(wl_resource_get_user_data(r));
}
static void PosSetSize(wl_client*, wl_resource* r, int32_t w, int32_t h) {
  if (w <= 0 || h <= 0 || w > kMaxCoordinate || h > kMaxCoordinate) {
    wl_resource_post_error(r, XDG_POSITIONER_ERROR_INVALID_INPUT,
                           "bad positioner size");
    return;
  }
  Pos(r)->w = w;
  Pos(r)->h = h;
  Pos(r)->has_size = true;
}
static void PosSetAnchorRect(wl_client*,
                             wl_resource* r,
                             int32_t x,
                             int32_t y,
                             int32_t w,
                             int32_t h) {
  if (w < 0 || h < 0 || !InRange(x) || !InRange(y) || !InRange(w) ||
      !InRange(h)) {
    wl_resource_post_error(r, XDG_POSITIONER_ERROR_INVALID_INPUT,
                           "bad anchor rectangle");
    return;
  }
  Positioner* p = Pos(r);
  p->ax = x;
  p->ay = y;
  p->aw = w;
  p->ah = h;
  p->has_anchor_rect = true;
}
static void PosSetAnchor(wl_client*, wl_resource* r, uint32_t a) {
  if (a > XDG_POSITIONER_ANCHOR_BOTTOM_RIGHT) {
    wl_resource_post_error(r, XDG_POSITIONER_ERROR_INVALID_INPUT, "bad anchor");
    return;
  }
  Pos(r)->anchor = a;
}
static void PosSetGravity(wl_client*, wl_resource* r, uint32_t g) {
  if (g > XDG_POSITIONER_GRAVITY_BOTTOM_RIGHT) {
    wl_resource_post_error(r, XDG_POSITIONER_ERROR_INVALID_INPUT,
                           "bad gravity");
    return;
  }
  Pos(r)->gravity = g;
}
static void PosSetConstraint(wl_client*, wl_resource* r, uint32_t v) {
  Pos(r)->constraint = v;
}
static void PosSetOffset(wl_client*, wl_resource* r, int32_t x, int32_t y) {
  if (!InRange(x) || !InRange(y)) {
    wl_resource_post_error(r, XDG_POSITIONER_ERROR_INVALID_INPUT, "bad offset");
    return;
  }
  Pos(r)->ox = x;
  Pos(r)->oy = y;
}
static void PosSetReactive(wl_client*, wl_resource*) {}
static void PosSetParentSize(wl_client*, wl_resource*, int32_t, int32_t) {}
static void PosSetParentConfigure(wl_client*, wl_resource*, uint32_t) {}
static const struct xdg_positioner_interface kPosImpl = {
    ResourceDestroy,  PosSetSize,           PosSetAnchorRect, PosSetAnchor,
    PosSetGravity,    PosSetConstraint,     PosSetOffset,     PosSetReactive,
    PosSetParentSize, PosSetParentConfigure};

// A role object whose wl_surface is gone: any request but destroy is an
// error.
static Surface* Live(wl_resource* r) {
  Surface* s = FromResource(r);
  if (!s)
    wl_resource_post_error(r, XDG_SURFACE_ERROR_DEFUNCT_ROLE_OBJECT,
                           "its wl_surface was destroyed");
  return s;
}

// toplevel
static void TlSetParent(wl_client*, wl_resource*, wl_resource*) {}
static void TlSetTitle(wl_client*, wl_resource*, const char*) {}
static void TlSetAppId(wl_client*, wl_resource* r, const char* app_id) {
  Surface* s = Live(r);
  if (!s)
    return;
  Impl* c = s->c;
  // Decided by the first buffer: a toplevel bound to an area keeps it.
  if (s->bound || s->mapped || s->rejected)
    return;
  int64_t area;
  if (!ParseArea(app_id, &area))
    return;
  Area& a = c->areas[area];
  if (a.toplevel && a.toplevel != s) {
    OC_LOG("client %d: area %" PRId64 " already has a page", s->owner->id,
           area);
    return;
  }
  a.toplevel = s;
  s->area = area;
  s->bound = true;
  if (s->initial_commit)
    SendConfigure(c, s);  // now with the area's size
}
static void TlShowMenu(wl_client*,
                       wl_resource*,
                       wl_resource*,
                       uint32_t,
                       int32_t,
                       int32_t) {}
static void TlMove(wl_client*, wl_resource*, wl_resource*, uint32_t) {}
static void TlResize(wl_client*,
                     wl_resource*,
                     wl_resource*,
                     uint32_t,
                     uint32_t) {}
static void TlSetSize(wl_client*, wl_resource*, int32_t, int32_t) {}
static void TlNoArgs(wl_client*, wl_resource*) {}
static void TlSetFullscreen(wl_client*, wl_resource*, wl_resource*) {}
static const struct xdg_toplevel_interface kTlImpl = {
    ResourceDestroy, TlSetParent,     TlSetTitle, TlSetAppId, TlShowMenu,
    TlMove,          TlResize,        TlSetSize,  TlSetSize,  TlNoArgs,
    TlNoArgs,        TlSetFullscreen, TlNoArgs,   TlNoArgs};

// popup
static void PopupGrab(wl_client*, wl_resource* r, wl_resource*, uint32_t) {
  // The serial isn't checked: a select opened from the keyboard grabs with
  // a key serial.
  if (Surface* s = Live(r))
    s->grab = true;
}
static void PopupReposition(wl_client*,
                            wl_resource* r,
                            wl_resource* pos,
                            uint32_t token) {
  Surface* s = Live(r);
  if (!s)
    return;
  if (!Pos(pos)->has_size || !Pos(pos)->has_anchor_rect) {
    wl_resource_post_error(r, XDG_WM_BASE_ERROR_INVALID_POSITIONER,
                           "incomplete positioner");
    return;
  }
  s->positioner = *Pos(pos);
  xdg_popup_send_repositioned(r, token);
  SendConfigure(s->c, s);
}
static const struct xdg_popup_interface kPopupImpl = {
    ResourceDestroy, PopupGrab, PopupReposition};

static void RoleDestroyed(wl_resource* r) {
  Surface* s = FromResource(r);
  if (!s)
    return;
  Impl* c = s->c;
  if (s->role == Role::Popup)
    s->owner->popups--;
  Unmap(c, s);
  Unbind(c, s);
  s->role_resource = nullptr;
  // The next role object starts over (xdg-shell: like a new surface).
  s->initial_commit = s->configured = s->rejected = s->grab = false;
  s->buf_w = s->buf_h = 0;
}

// xdg_surface
static void XsDestroy(wl_client*, wl_resource* r) {
  Surface* s = FromResource(r);
  if (s && s->role_resource) {
    wl_resource_post_error(r, XDG_SURFACE_ERROR_DEFUNCT_ROLE_OBJECT,
                           "destroyed before its role object");
    return;
  }
  wl_resource_destroy(r);
}

static bool CanTakeRole(wl_resource* r, Surface* s, Role role) {
  if (s->role_resource) {
    wl_resource_post_error(r, XDG_SURFACE_ERROR_ALREADY_CONSTRUCTED,
                           "already has a role object");
    return false;
  }
  if (s->role != Role::None && s->role != role) {
    wl_resource_post_error(r, XDG_WM_BASE_ERROR_ROLE, "has another role");
    return false;
  }
  return true;
}

static void XsGetToplevel(wl_client* client, wl_resource* r, uint32_t id) {
  Surface* s = Live(r);
  if (!s || !CanTakeRole(r, s, Role::Toplevel))
    return;
  auto* t = wl_resource_create(client, &xdg_toplevel_interface,
                               wl_resource_get_version(r), id);
  if (!t) {
    wl_client_post_no_memory(client);
    return;
  }
  wl_resource_set_implementation(t, &kTlImpl, s, RoleDestroyed);
  s->role = Role::Toplevel;
  s->role_resource = t;
  s->initial_commit = s->configured = s->has_geometry = s->rejected = false;
  s->view = s->c->next_view++;
}

static void XsGetPopup(wl_client* client,
                       wl_resource* r,
                       uint32_t id,
                       wl_resource* parent,
                       wl_resource* positioner) {
  Surface* s = Live(r);
  if (!s || !CanTakeRole(r, s, Role::Popup))
    return;
  Surface* p = parent ? FromResource(parent) : nullptr;
  if (!p || !p->role_resource ||
      (p->role != Role::Toplevel && p->role != Role::Popup)) {
    wl_resource_post_error(r, XDG_WM_BASE_ERROR_INVALID_POPUP_PARENT,
                           "a popup needs a live xdg parent");
    return;
  }
  if (!Pos(positioner)->has_size || !Pos(positioner)->has_anchor_rect) {
    wl_resource_post_error(r, XDG_WM_BASE_ERROR_INVALID_POSITIONER,
                           "incomplete positioner");
    return;
  }
  ClientState* cs = s->owner;
  if (cs->popups >= s->c->options.limits.max_popups) {
    KillClient(cs, "too many popups");
    return;
  }
  auto* pr = wl_resource_create(client, &xdg_popup_interface,
                                wl_resource_get_version(r), id);
  if (!pr) {
    wl_client_post_no_memory(client);
    return;
  }
  wl_resource_set_implementation(pr, &kPopupImpl, s, RoleDestroyed);
  cs->popups++;
  s->role = Role::Popup;
  s->role_resource = pr;
  s->initial_commit = s->configured = s->has_geometry = s->grab = false;
  s->parent = p;
  s->positioner = *Pos(positioner);
  s->view = s->c->next_view++;
  // A popup belongs to its parent's area; one of a page without an area is
  // dismissed and never reported.
  s->area = p->area;
  s->rejected = p->rejected || !(p->bound || p->role == Role::Popup);
}

static void XsSetGeometry(wl_client*,
                          wl_resource* r,
                          int32_t x,
                          int32_t y,
                          int32_t w,
                          int32_t h) {
  Surface* s = Live(r);
  if (!s)
    return;
  if (w <= 0 || h <= 0 || !InRange(x) || !InRange(y) || !InRange(w) ||
      !InRange(h)) {
    wl_resource_post_error(r, XDG_SURFACE_ERROR_INVALID_SIZE,
                           "bad window geometry");
    return;
  }
  s->pending_geometry = true;
  s->pgx = x;
  s->pgy = y;
  s->pgw = w;
  s->pgh = h;
}
static void XsAck(wl_client*, wl_resource* r, uint32_t) {
  if (Surface* s = Live(r))
    s->configured = true;
}
static const struct xdg_surface_interface kXsImpl = {
    XsDestroy, XsGetToplevel, XsGetPopup, XsSetGeometry, XsAck};

static void XdgSurfaceDestroyed(wl_resource* r) {
  if (Surface* s = FromResource(r))
    s->xdg_surface = nullptr;
}

static void WmCreatePositioner(wl_client* client, wl_resource* r, uint32_t id) {
  auto* p = wl_resource_create(client, &xdg_positioner_interface,
                               wl_resource_get_version(r), id);
  if (!p) {
    wl_client_post_no_memory(client);
    return;
  }
  wl_resource_set_implementation(p, &kPosImpl, new Positioner(),
                                 [](wl_resource* res) { delete Pos(res); });
}
static void WmGetXdgSurface(wl_client* client,
                            wl_resource* r,
                            uint32_t id,
                            wl_resource* surface) {
  Surface* s = FromResource(surface);
  if (s->xdg_surface || (s->role != Role::None && s->role != Role::Toplevel &&
                         s->role != Role::Popup)) {
    wl_resource_post_error(r, XDG_WM_BASE_ERROR_ROLE,
                           "the surface has another role");
    return;
  }
  if (s->buf_w > 0 || (s->pending_attach && s->pending_buffer)) {
    wl_resource_post_error(r, XDG_WM_BASE_ERROR_INVALID_SURFACE_STATE,
                           "the surface already has a buffer");
    return;
  }
  auto* x = wl_resource_create(client, &xdg_surface_interface,
                               wl_resource_get_version(r), id);
  if (!x) {
    wl_client_post_no_memory(client);
    return;
  }
  wl_resource_set_implementation(x, &kXsImpl, s, XdgSurfaceDestroyed);
  s->xdg_surface = x;
}
static void WmPong(wl_client*, wl_resource*, uint32_t) {}
static const struct xdg_wm_base_interface kWmImpl = {
    ResourceDestroy, WmCreatePositioner, WmGetXdgSurface, WmPong};
static void BindWm(wl_client* client,
                   void* data,
                   uint32_t version,
                   uint32_t id) {
  BindResource(client, data, &xdg_wm_base_interface, version, id, &kWmImpl);
}

// ---------------------------------------------------------------------------
// wl_surface / wl_compositor

static void StopListening(Surface* s) {
  if (s->pending_listening) {
    wl_list_remove(&s->pending_buffer_listener.link);
    s->pending_listening = false;
  }
}

// The client destroyed the buffer it attached before committing: as if it
// had attached none.
static void PendingBufferGone(wl_listener* listener, void*) {
  Surface* s = wl_container_of(listener, s, pending_buffer_listener);
  wl_list_remove(&listener->link);
  s->pending_listening = false;
  s->pending_buffer = nullptr;
}

static void SurfaceAttach(wl_client*,
                          wl_resource* r,
                          wl_resource* buffer,
                          int32_t,
                          int32_t) {
  Surface* s = FromResource(r);
  StopListening(s);
  s->pending_buffer = buffer;
  s->pending_attach = true;
  if (buffer) {
    s->pending_buffer_listener.notify = PendingBufferGone;
    wl_resource_add_destroy_listener(buffer, &s->pending_buffer_listener);
    s->pending_listening = true;
  }
}
static void SurfaceDamage(wl_client*,
                          wl_resource*,
                          int32_t,
                          int32_t,
                          int32_t,
                          int32_t) {}
static void SurfaceFrame(wl_client* client, wl_resource* r, uint32_t id) {
  Surface* s = FromResource(r);
  if (s->pending_frames.size() + s->frames.size() >= kMaxFrameCallbacks) {
    KillClient(s->owner, "too many frame callbacks");
    return;
  }
  auto* cb = wl_resource_create(client, &wl_callback_interface, 1, id);
  if (!cb) {
    wl_client_post_no_memory(client);
    return;
  }
  wl_resource_set_implementation(cb, nullptr, s, [](wl_resource* res) {
    Surface* owner = FromResource(res);
    if (!owner)
      return;
    RemoveFrom(owner->pending_frames, res);
    RemoveFrom(owner->frames, res);
  });
  s->pending_frames.push_back(cb);
}
static void SurfaceSetRegion(wl_client*, wl_resource*, wl_resource*) {}
static void SurfaceSetTransform(wl_client*, wl_resource* r, int32_t transform) {
  if (transform != WL_OUTPUT_TRANSFORM_NORMAL)
    wl_resource_post_error(r, WL_SURFACE_ERROR_INVALID_TRANSFORM,
                           "only the normal transform is supported");
}
static void SurfaceSetScale(wl_client*, wl_resource* r, int32_t scale) {
  if (scale < 1 || scale > kMaxBufferScale) {
    wl_resource_post_error(r, WL_SURFACE_ERROR_INVALID_SCALE, "bad scale");
    return;
  }
  FromResource(r)->pending_scale = scale;
}

// A toplevel's first buffer: it is shown only if it holds an area.
static bool Admit(Impl* c, Surface* s) {
  if (s->rejected)
    return false;
  if (s->role == Role::Toplevel && !s->bound) {
    OC_LOG("client %d: a toplevel without a free area, closed", s->owner->id);
    xdg_toplevel_send_close(s->role_resource);
    s->rejected = true;
    return false;
  }
  return true;
}

static void SurfaceCommit(wl_client*, wl_resource* r) {
  Surface* s = FromResource(r);
  Impl* c = s->c;
  s->scale = s->pending_scale;
  for (wl_resource* cb : s->pending_frames)
    s->frames.push_back(cb);
  s->pending_frames.clear();
  if (!s->frames.empty())
    EnsureTick(c);
  if (s->pending_geometry) {
    s->has_geometry = true;
    s->gx = s->pgx;
    s->gy = s->pgy;
    s->gw = s->pgw;
    s->gh = s->pgh;
    s->pending_geometry = false;
  }
  StopListening(s);
  wl_resource* buffer = s->pending_attach ? s->pending_buffer : nullptr;
  bool attached = s->pending_attach;
  s->pending_attach = false;
  s->pending_buffer = nullptr;

  if (s->role == Role::Cursor) {
    if (attached)
      CursorCommit(c, s, buffer);
    ReleaseBuffer(buffer);
    SendFrameDone(s);
    return;
  }
  if (s->role != Role::Toplevel && s->role != Role::Popup) {
    ReleaseBuffer(buffer);
    return;
  }
  if (!s->xdg_surface || !s->role_resource) {  // its role object is gone
    ReleaseBuffer(buffer);
    return;
  }
  if (!s->initial_commit) {
    if (buffer) {
      wl_resource_post_error(s->xdg_surface,
                             XDG_SURFACE_ERROR_UNCONFIGURED_BUFFER,
                             "a buffer before the first configure");
      return;
    }
    s->initial_commit = true;
    if (s->rejected && s->role == Role::Popup)
      xdg_popup_send_popup_done(s->role_resource);
    else
      SendConfigure(c, s);
    return;
  }
  if (!attached) {
    if (s->mapped)
      ReportMove(c, s);
    return;
  }
  if (!buffer) {  // a null attach unmaps; the next commit starts over
    Unmap(c, s);
    s->buf_w = s->buf_h = 0;
    s->initial_commit = s->configured = false;
    return;
  }
  if (!s->configured) {
    wl_resource_post_error(s->xdg_surface,
                           XDG_SURFACE_ERROR_UNCONFIGURED_BUFFER,
                           "a buffer before acking a configure");
    return;
  }
  if (!Admit(c, s)) {
    ReleaseBuffer(buffer);
    return;
  }
  ShmBuffer* shm = ShmBufferFrom(buffer);
  if (!shm) {
    KillClient(s->owner, "a buffer of an unknown kind");
    return;
  }
  bool first = !s->mapped;
  if (!first && s->awaiting_present) {
    Defer(s, buffer);  // the previous one (if any) is released
    return;
  }
  // Shown now: a buffer still held from before is older, never shown after.
  DropDeferred(s);
  if (first) {
    s->buf_w = shm->width;
    s->buf_h = shm->height;
    s->mapped = true;
    c->stack.push_back(s);
    for (wl_resource* o : s->owner->outputs)
      wl_surface_send_enter(r, o);
    if (Callable(c) && c->cb.view_added)
      c->cb.view_added(c->cb.data, s->area, s->view, s->role == Role::Popup);
  }
  if (!Present(c, s, buffer))
    return;
  if (first) {
    UpdateKeyboardFocus(c);
    RefreshPointer(c);
  }
}

static const struct wl_surface_interface kSurfaceImpl = {
    ResourceDestroy,  SurfaceAttach,    SurfaceDamage, SurfaceFrame,
    SurfaceSetRegion, SurfaceSetRegion, SurfaceCommit, SurfaceSetTransform,
    SurfaceSetScale,  SurfaceDamage};

static void SurfaceDestroyed(wl_resource* r) {
  Surface* s = FromResource(r);
  Impl* c = s->c;
  StopListening(s);
  DropDeferred(s);
  if (s->role == Role::Popup && s->role_resource)
    s->owner->popups--;
  Unmap(c, s);
  Unbind(c, s);
  if (c->cursor_surface == s)
    c->cursor_surface = nullptr;
  for (wl_resource* cb : s->frames)
    wl_resource_set_user_data(cb, nullptr);
  for (wl_resource* cb : s->pending_frames)
    wl_resource_set_user_data(cb, nullptr);
  if (s->xdg_surface)
    wl_resource_set_user_data(s->xdg_surface, nullptr);
  if (s->role_resource)
    wl_resource_set_user_data(s->role_resource, nullptr);
  for (Surface* other : c->surfaces)
    if (other->parent == s)
      other->parent = nullptr;
  c->surfaces.erase(std::remove(c->surfaces.begin(), c->surfaces.end(), s),
                    c->surfaces.end());
  s->owner->surfaces--;
  delete s;
}

static void RegionNoop(wl_client*,
                       wl_resource*,
                       int32_t,
                       int32_t,
                       int32_t,
                       int32_t) {}
static const struct wl_region_interface kRegionImpl = {ResourceDestroy,
                                                       RegionNoop, RegionNoop};

static void CompositorCreateSurface(wl_client* client,
                                    wl_resource* r,
                                    uint32_t id) {
  ClientState* cs = ClientOfResource(r);
  Impl* c = cs->c;
  if (cs->surfaces >= c->options.limits.max_surfaces) {
    KillClient(cs, "too many surfaces");
    return;
  }
  wl_resource* res = wl_resource_create(client, &wl_surface_interface,
                                        wl_resource_get_version(r), id);
  if (!res) {
    wl_client_post_no_memory(client);
    return;
  }
  auto* s = new Surface();
  s->c = c;
  s->owner = cs;
  s->resource = res;
  wl_resource_set_implementation(res, &kSurfaceImpl, s, SurfaceDestroyed);
  c->surfaces.push_back(s);
  cs->surfaces++;
}
static void CompositorCreateRegion(wl_client* client,
                                   wl_resource* r,
                                   uint32_t id) {
  auto* region = wl_resource_create(client, &wl_region_interface, 1, id);
  if (!region) {
    wl_client_post_no_memory(client);
    return;
  }
  wl_resource_set_implementation(region, &kRegionImpl, nullptr, nullptr);
}
static const struct wl_compositor_interface kCompositorImpl = {
    CompositorCreateSurface, CompositorCreateRegion};
static void BindCompositor(wl_client* client,
                           void* data,
                           uint32_t version,
                           uint32_t id) {
  BindResource(client, data, &wl_compositor_interface, version, id,
               &kCompositorImpl);
}

// subcompositor: gives the role, draws nothing (GTK 3 doesn't need it here).
static void SubsurfaceNoop(wl_client*, wl_resource*) {}
static void SubsurfacePos(wl_client*, wl_resource*, int32_t, int32_t) {}
static void SubsurfaceStack(wl_client*, wl_resource*, wl_resource*) {}
static const struct wl_subsurface_interface kSubsurfaceImpl = {
    ResourceDestroy, SubsurfacePos,  SubsurfaceStack,
    SubsurfaceStack, SubsurfaceNoop, SubsurfaceNoop};
static void SubGet(wl_client* client,
                   wl_resource* r,
                   uint32_t id,
                   wl_resource* surface,
                   wl_resource* parent) {
  Surface* s = FromResource(surface);
  if (s->role != Role::None || s->xdg_surface || surface == parent) {
    wl_resource_post_error(r, WL_SUBCOMPOSITOR_ERROR_BAD_SURFACE,
                           "the surface has another role");
    return;
  }
  auto* sub = wl_resource_create(client, &wl_subsurface_interface, 1, id);
  if (!sub) {
    wl_client_post_no_memory(client);
    return;
  }
  wl_resource_set_implementation(sub, &kSubsurfaceImpl, nullptr, nullptr);
  s->role = Role::Subsurface;
}
static const struct wl_subcompositor_interface kSubImpl = {ResourceDestroy,
                                                           SubGet};
static void BindSub(wl_client* client,
                    void* data,
                    uint32_t version,
                    uint32_t id) {
  BindResource(client, data, &wl_subcompositor_interface, version, id,
               &kSubImpl);
}

// ---------------------------------------------------------------------------
// Clients

struct CountedResource {
  wl_listener listener;
  ClientState* cs;
};

static void CountedGone(wl_listener* listener, void*) {
  CountedResource* counted = wl_container_of(listener, counted, listener);
  counted->cs->objects--;
  wl_list_remove(&listener->link);
  delete counted;
}

// Every object a client makes counts against kMaxObjectsPerClient.
static void ResourceCreated(wl_listener* listener, void* data) {
  ClientState* cs = wl_container_of(listener, cs, created_listener);
  auto* resource = static_cast<wl_resource*>(data);
  auto* counted = new CountedResource();
  counted->cs = cs;
  counted->listener.notify = CountedGone;
  wl_resource_add_destroy_listener(resource, &counted->listener);
  if (++cs->objects > kMaxObjectsPerClient)
    KillClient(cs, "too many objects");
}

static gboolean Reap(gpointer data) {
  auto* c = static_cast<Impl*>(data);
  g_source_unref(c->reap_source);
  c->reap_source = nullptr;
  std::vector<ClientState*> dead;
  dead.swap(c->dead);
  for (ClientState* cs : dead) {
    if (!cs->removed_by_host && Callable(c) && c->cb.client_gone)
      c->cb.client_gone(c->cb.data, cs->id);
    delete cs;
  }
  return G_SOURCE_REMOVE;
}

// libwayland is done with the client: its resources are destroyed right
// after this (or were just before). The state lives until Reap, on idle,
// where client_gone is reported once its views have been removed.
static void ClientDestroyed(wl_listener* listener, void*) {
  ClientState* cs = wl_container_of(listener, cs, destroy_listener);
  Impl* c = cs->c;
  wl_list_remove(&listener->link);
  OC_LOG("client %d disconnected", cs->id);
  cs->gone = true;
  cs->client = nullptr;
  c->clients.erase(cs->id);
  c->dead.push_back(cs);
  if (!c->reap_source && !c->dying) {
    c->reap_source = g_idle_source_new();
    g_source_set_callback(c->reap_source, Reap, c, nullptr);
    g_source_attach(c->reap_source, c->context);
  }
}

static void DestroyDeferred(Impl* c);

static gboolean DestroyLater(gpointer data) {
  auto* c = static_cast<Impl*>(data);
  g_source_unref(c->destroy_source);
  c->destroy_source = nullptr;
  DestroyDeferred(c);
  return G_SOURCE_REMOVE;
}

static void ScheduleDestroy(Impl* c, int client_id) {
  c->to_destroy.push_back(client_id);
  if (c->destroy_source || c->dying)
    return;
  c->destroy_source = g_idle_source_new();
  g_source_set_callback(c->destroy_source, DestroyLater, c, nullptr);
  g_source_attach(c->destroy_source, c->context);
}

static void DestroyDeferred(Impl* c) {
  std::vector<int> ids;
  ids.swap(c->to_destroy);
  for (int id : ids) {
    auto it = c->clients.find(id);
    if (it != c->clients.end() && it->second->client)
      wl_client_destroy(it->second->client);
  }
}

static gboolean Dispatch(gint, GIOCondition, gpointer data) {
  auto* c = static_cast<Impl*>(data);
  c->dispatching = true;
  wl_event_loop_dispatch(c->loop, 0);
  c->dispatching = false;
  DestroyDeferred(c);
  Flush(c);
  return G_SOURCE_CONTINUE;
}

// ---------------------------------------------------------------------------
// Compositor

Compositor::Compositor() : impl_(new Impl()) {}

std::unique_ptr<Compositor> Compositor::create(const Options& options,
                                               const Callbacks& callbacks) {
  std::unique_ptr<Compositor> self(new Compositor());
  Impl* c = self->impl_.get();
  c->options = options;
  c->cb = callbacks;
  c->context = g_main_context_ref_thread_default();
  c->display = wl_display_create();
  if (!c->display)
    return nullptr;
  c->loop = wl_display_get_event_loop(c->display);
  bool ok =
      wl_global_create(c->display, &wl_compositor_interface, 4, c,
                       BindCompositor) &&
      wl_global_create(c->display, &wl_subcompositor_interface, 1, c,
                       BindSub) &&
      wl_global_create(c->display, &wl_output_interface, 3, c, BindOutput) &&
      wl_global_create(c->display, &xdg_wm_base_interface, 3, c, BindWm);
  if (!ok || !InitKeymap(c))
    return nullptr;
  CreateShmGlobal(c);
  CreateSeatGlobals(c);
  c->loop_source = g_unix_fd_source_new(wl_event_loop_get_fd(c->loop), G_IO_IN);
  g_source_set_callback(c->loop_source, (GSourceFunc)(void*)Dispatch, c,
                        nullptr);
  g_source_attach(c->loop_source, c->context);
  return self;
}

Compositor::~Compositor() {
  Impl* c = impl_.get();
  c->dying = true;  // no callbacks from here on
  if (c->display) {
    wl_display_destroy_clients(c->display);
    wl_display_destroy(c->display);
  }
  for (ClientState* cs : c->dead)
    delete cs;
  c->dead.clear();
  for (GSource** source : {&c->loop_source, &c->tick_source, &c->reap_source,
                           &c->dismiss_source, &c->destroy_source})
    if (*source) {
      g_source_destroy(*source);
      g_source_unref(*source);
      *source = nullptr;
    }
  FreeSeat(c);
  if (c->context)
    g_main_context_unref(c->context);
}

int Compositor::add_client(int* client_id) {
  Impl* c = impl_.get();
  int connected = 0;
  for (auto& [id, cs] : c->clients)
    if (!cs->removed_by_host)
      connected++;
  if (connected >= c->options.limits.max_clients) {
    OC_LOG("refused a client: %d already", connected);
    return -1;
  }
  int fds[2];
  if (socketpair(AF_UNIX, SOCK_STREAM | SOCK_CLOEXEC, 0, fds) != 0)
    return -1;
  wl_client* client = wl_client_create(c->display, fds[0]);
  if (!client) {
    close(fds[0]);
    close(fds[1]);
    return -1;
  }
  auto* cs = new ClientState();
  cs->c = c;
  cs->id = c->next_client_id++;
  cs->client = client;
  cs->destroy_listener.notify = ClientDestroyed;
  wl_client_add_destroy_listener(client, &cs->destroy_listener);
  cs->created_listener.notify = ResourceCreated;
  wl_client_add_resource_created_listener(client, &cs->created_listener);
  c->clients[cs->id] = cs;
  if (client_id)
    *client_id = cs->id;
  return fds[1];
}

void Compositor::remove_client(int client_id) {
  Impl* c = impl_.get();
  auto it = c->clients.find(client_id);
  if (it == c->clients.end())
    return;
  if (it->second->removed_by_host)
    return;
  it->second->removed_by_host = true;
  // On idle, never under the caller: it may be inside one of our callbacks,
  // with that client's surfaces still in use.
  ScheduleDestroy(c, client_id);
}

void Compositor::set_size(int64_t area, int w, int h, int scale) {
  Impl* c = impl_.get();
  Area& a = c->areas[area];
  const Area before = a;
  a.w = std::max(1, std::min(w, kMaxAreaSize));
  a.h = std::max(1, std::min(h, kMaxAreaSize));
  a.scale = std::max(1, std::min(scale, kMaxBufferScale));
  a.sized = true;
  // One output for every area: the latest scale (one window, one scale).
  c->output_scale = a.scale;
  UpdateOutputs(c);
  if (before.sized && before.w == a.w && before.h == a.h) {
    Flush(c);
    return;
  }
  if (a.toplevel && a.toplevel->initial_commit)
    SendConfigure(c, a.toplevel);
  for (Surface* s : c->surfaces)  // keep its popups inside
    if (s->role == Role::Popup && s->area == area && s->initial_commit &&
        !s->rejected)
      SendConfigure(c, s);
  Flush(c);
}

void Compositor::view_presented(int64_t area, uint32_t view) {
  Impl* c = impl_.get();
  for (Surface* s : c->surfaces) {
    if (s->view != view || s->area != area || s->role == Role::None)
      continue;
    s->awaiting_present = false;
    // Frame callbacks go out on the next tick; a buffer held meanwhile is
    // shown now.
    if (s->deferred && s->mapped) {
      wl_resource* buffer = s->deferred;
      StopDeferred(s);
      Present(c, s, buffer);
      Flush(c);
    }
    return;
  }
}

void Compositor::dismiss_popups(int64_t area) {
  DismissPopups(impl_.get(), area);
}

}  // namespace oc
