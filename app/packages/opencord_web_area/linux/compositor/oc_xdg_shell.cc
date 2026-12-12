// xdg-shell for the plugin pages' compositor: toplevels bound to areas,
// popups placed inside them, and the xdg-shell state machine checked.
// Started from the trial's spike_compositor.cc.
#include <algorithm>
#include <cinttypes>
#include <cstring>

#include "oc_compositor_internal.h"
#include "xdg-shell-server-protocol.h"

namespace oc {

static Surface* FromResource(wl_resource* r) {
  return static_cast<Surface*>(wl_resource_get_user_data(r));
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

void Unbind(Impl* c, Surface* s) {
  if (!s->bound)
    return;
  auto it = c->areas.find(s->area);
  if (it != c->areas.end() && it->second.toplevel == s)
    it->second.toplevel = nullptr;
  s->bound = false;
}

// popup_done, and the popup is unmapped and never reported again: a popup
// told it is closed (dismissed, or its parent went) mustn't stay drawn.
void PopupDone(Impl* c, Surface* s) {
  if (s->role != Role::Popup || !s->role_resource || s->rejected)
    return;
  s->rejected = true;
  s->escape_sent = false;
  xdg_popup_send_popup_done(s->role_resource);
  Unmap(c, s);
}

Surface* TopGrabPopup(Impl* c, int64_t area) {
  for (auto it = c->stack.rbegin(); it != c->stack.rend(); ++it)
    if ((*it)->role == Role::Popup && (*it)->grab && !(*it)->dismissed &&
        !(*it)->rejected && (*it)->area == area && Alive(*it))
      return *it;
  return nullptr;
}

// ---------------------------------------------------------------------------
// xdg-shell

void SendConfigure(Impl* c, Surface* s) {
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
// Binds the toplevel to the area its app_id asked for, if the host sized it,
// expects this client there, and no other page holds it. Tried at
// set_app_id, when set_size or expect_area names the area, and at the first
// buffer, so the order of the three doesn't matter. Never creates an Area:
// a client could make entries for any number it likes.
static bool TryBind(Impl* c, Surface* s) {
  if (s->bound)
    return true;
  if (!s->wants_area || s->mapped || s->rejected || s->role != Role::Toplevel ||
      !s->role_resource)
    return false;
  const int64_t area = s->wanted_area;
  auto it = c->areas.find(area);
  const std::vector<int64_t>& expected = s->owner->expected_areas;
  if (it == c->areas.end() || !it->second.sized ||
      std::find(expected.begin(), expected.end(), area) == expected.end())
    return false;
  Area& a = it->second;
  if (a.toplevel && a.toplevel != s)
    return false;
  a.toplevel = s;
  s->area = area;
  s->bound = true;
  if (s->initial_commit)
    SendConfigure(c, s);  // now with the area's size
  return true;
}

void RetryBindings(Impl* c, int64_t area) {
  for (Surface* s : c->surfaces)
    if (s->role == Role::Toplevel && !s->bound && s->wants_area &&
        s->wanted_area == area && Alive(s) && TryBind(c, s))
      return;  // one page an area
}

static void TlSetParent(wl_client*, wl_resource*, wl_resource*) {}
static void TlSetTitle(wl_client*, wl_resource*, const char*) {}
static void TlSetAppId(wl_client*, wl_resource* r, const char* app_id) {
  Surface* s = Live(r);
  if (!s)
    return;
  // A toplevel bound to an area keeps it.
  if (s->bound || s->mapped || s->rejected)
    return;
  int64_t area;
  if (!ParseArea(app_id, &area))
    return;
  s->wants_area = true;
  s->wanted_area = area;
  TryBind(s->c, s);  // or later, when the host sizes and expects it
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
  s->dismissed = s->escape_sent = false;
  s->parent = nullptr;
  s->wants_area = false;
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
  s->wants_area = false;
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
  s->dismissed = s->escape_sent = false;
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

// A toplevel's first buffer: it is shown only if it holds an area.
bool Admit(Impl* c, Surface* s) {
  if (s->rejected)
    return false;
  if (s->role == Role::Toplevel && !TryBind(c, s)) {
    OC_LOG(
        "client %d: a toplevel without a sized, expected, free area, "
        "closed",
        s->owner->id);
    xdg_toplevel_send_close(s->role_resource);
    s->rejected = true;
    return false;
  }
  return true;
}

void CreateXdgShellGlobal(Impl* c) {
  wl_global_create(c->display, &xdg_wm_base_interface, 3, c, BindWm);
}

}  // namespace oc
