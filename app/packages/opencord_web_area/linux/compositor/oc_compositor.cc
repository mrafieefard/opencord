// The plugin pages' compositor: clients, limits, surfaces, the output and
// the public calls (xdg-shell in oc_xdg_shell.cc, copies and pacing in
// oc_frames.cc). See oc_compositor.h; started from the trial's
// spike_compositor.cc (docs/superpowers/specs/
// 2026-12-11-compositor-trial-findings.md).
//
// Globals, a fixed allow-list: wl_compositor 4, wl_subcompositor 1 (role
// only), wl_shm 1 (ours, oc_shm.cc), wl_output 3, wl_seat 5,
// wl_data_device_manager 3 (selection only), xdg_wm_base 3
// (oc_xdg_shell.cc), zwp_text_input_manager_v3 1 (oc_seat.cc), and
// zwp_linux_dmabuf_v1 4 when GPU buffers are on (oc_dmabuf.cc).
#include <glib-unix.h>
#include <sys/socket.h>
#include <unistd.h>

#include <algorithm>
#include <cinttypes>
#include <cstring>

#include "oc_compositor_internal.h"
#include "xdg-shell-server-protocol.h"  // popup_done, surface errors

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

static gboolean FlushNow(gpointer data) {
  auto* c = static_cast<Impl*>(data);
  g_source_unref(c->flush_source);
  c->flush_source = nullptr;
  wl_display_flush_clients(c->display);
  return G_SOURCE_REMOVE;
}

// Events go out from the main loop, never from inside the caller:
// wl_display_flush_clients destroys a client whose socket is dead, and Flush
// is called while libwayland is handling a request or tearing a client down,
// where that destroys the client twice or under its own handler.
void Flush(Impl* c) {
  if (c->flush_source || c->dying || !c->display)
    return;
  c->flush_source = g_idle_source_new();
  g_source_set_priority(c->flush_source, G_PRIORITY_HIGH);
  g_source_set_callback(c->flush_source, FlushNow, c, nullptr);
  g_source_attach(c->flush_source, c->context);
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

static void ReleaseBuffer(wl_resource* buffer) {
  if (buffer)
    wl_buffer_send_release(buffer);
}

static Surface* FromResource(wl_resource* r) {
  return static_cast<Surface*>(wl_resource_get_user_data(r));
}

bool InRange(int64_t v) {
  return v >= -kMaxCoordinate && v <= kMaxCoordinate;
}

bool Alive(const Surface* s) {
  return s && s->owner && !s->owner->gone && s->owner->client;
}

static ClientState* Lookup(Impl* c, wl_client* client) {
  for (auto& [id, cs] : c->clients)
    if (cs->client == client)
      return cs;
  return nullptr;
}

// A global's bind: the resource's user data is the client's state.
wl_resource* BindResource(wl_client* client,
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

void GeometryOrigin(Surface* s, int* x, int* y) {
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

void ReportMove(Impl* c, Surface* s) {
  if (!s->mapped || !Callable(c) || !c->cb.view_moved)
    return;
  ViewRect buffer, geometry;
  BufferOrigin(s, &buffer.x, &buffer.y);
  buffer.width = LogicalW(s);
  buffer.height = LogicalH(s);
  GeometryOrigin(s, &geometry.x, &geometry.y);
  if (s->role == Role::Popup) {
    // The rectangle it was given (inside the area), not the one it drew:
    // a client may ignore its configure. The embedder clips the buffer.
    geometry.width = s->pw;
    geometry.height = s->ph;
  } else {
    geometry.width = s->has_geometry ? s->gw : buffer.width;
    geometry.height = s->has_geometry ? s->gh : buffer.height;
  }
  c->cb.view_moved(c->cb.data, s->area, s->view, buffer, geometry);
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

void Unmap(Impl* c, Surface* s) {
  ForgetSurface(c, s);
  DropHeld(s);
  ForgetFrames(s);  // a read-back in flight, the dmabufs the embedder shows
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
      PopupDone(c, other);
      other->parent = nullptr;
    }
  RefreshPointer(c);
  UpdateKeyboardFocus(c);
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

  if (s->role == Role::Cursor) {  // frame callbacks go out on the tick
    if (attached)
      CursorCommit(c, s, buffer);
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
  if (!ShmBufferFrom(buffer) && !DmabufBufferFrom(buffer)) {
    KillClient(s->owner, "a buffer of an unknown kind");
    return;
  }
  ShowCommit(c, s, buffer);
}

static const struct wl_surface_interface kSurfaceImpl = {
    ResourceDestroy,  SurfaceAttach,    SurfaceDamage, SurfaceFrame,
    SurfaceSetRegion, SurfaceSetRegion, SurfaceCommit, SurfaceSetTransform,
    SurfaceSetScale,  SurfaceDamage};

static void SurfaceDestroyed(wl_resource* r) {
  Surface* s = FromResource(r);
  Impl* c = s->c;
  StopListening(s);
  DropHeld(s);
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
  // Its resources are destroyed after this, one by one: nothing may give
  // focus, offers or events to its surfaces meanwhile (Alive() is false).
  cs->gone = true;
  if (c->gpu)
    c->gpu->CancelClient(cs->id);  // its read-backs not started yet
  ForgetClient(c, cs);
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
      wl_global_create(c->display, &wl_output_interface, 3, c, BindOutput);
  if (!ok || !InitKeymap(c))
    return nullptr;
  CreateShmGlobal(c);
  CreateXdgShellGlobal(c);
  CreateSeatGlobals(c);
  CreateDmabufGlobal(c);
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
                           &c->dismiss_source, &c->destroy_source,
                           &c->flush_source})
    if (*source) {
      g_source_destroy(*source);
      g_source_unref(*source);
      *source = nullptr;
    }
  FreeDmabuf(c);  // after the clients: stops the read-back worker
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

void Compositor::expect_area(int client_id, int64_t area) {
  Impl* c = impl_.get();
  auto it = c->clients.find(client_id);
  if (it == c->clients.end())
    return;
  std::vector<int64_t>& areas = it->second->expected_areas;
  if (std::find(areas.begin(), areas.end(), area) == areas.end())
    areas.push_back(area);
  RetryBindings(c, area);  // its page may have asked for it already
  Flush(c);
}

// How large one of the client's buffers may be: as large as the app made
// any page of its own, within the two limits. Popups and cursors are held to
// the same: a client is only as large as its largest page.
int64_t BufferPixelLimit(const ClientState* cs) {
  const Impl* c = cs->c;
  const Limits& limits = c->options.limits;
  int64_t asked = 0;
  for (int64_t area : cs->expected_areas) {
    auto it = c->areas.find(area);
    if (it != c->areas.end())
      asked = std::max(asked, it->second.most_pixels);
  }
  return std::max(limits.max_buffer_pixels,
                  std::min(asked, limits.max_asked_buffer_pixels));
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
  // Before any client hears of it. Every area's: the others draw at the
  // output's scale too, before the app has given them theirs.
  for (auto& [id, other] : c->areas) {
    auto pixels = [&](int side) {
      return (int64_t)(side + 2 * kWindowMargin) * c->output_scale;
    };
    other.most_pixels =
        std::max(other.most_pixels, pixels(other.w) * pixels(other.h));
  }
  UpdateOutputs(c);
  if (!a.toplevel) {
    RetryBindings(c, area);  // a page that asked for it, configured if bound
    if (a.toplevel) {
      Flush(c);
      return;
    }
  }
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
  ViewPresented(impl_.get(), area, view);
}

void Compositor::dismiss_popups(int64_t area) {
  DismissPopups(impl_.get(), area);
}

}  // namespace oc
