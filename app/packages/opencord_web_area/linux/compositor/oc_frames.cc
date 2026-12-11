// Copies to the embedder: the only path from a client's buffer to a Frame or
// a cursor image, and how they are paced.
//
// - A mapped view is copied again only after the embedder presented its last
//   frame (view_presented). Until then the newest buffer is held, and the one
//   it replaces released. Frame callbacks are released after 100 ms even if
//   nothing is presented (the client isn't stalled), but that doesn't allow a
//   copy.
// - Every copy passes one gate: copies and maps per surface and per client
//   per second, and their cost in bytes per client per second (Limits). Past
//   them the buffer is held, and the 16 ms tick copies it when the second is
//   over. Nothing is dropped and no client is cut off for it.
// - Reads cost pixels, never strides (ReadShmPixels); rows read one by one
//   are charged at least 4 KiB each (ShmCopyCost).
#include <algorithm>

#include "oc_compositor_internal.h"

namespace oc {

constexpr int64_t kSecond = 1000000;               // µs
constexpr int64_t kFrameCallbackTimeout = 100000;  // µs

static void Roll(Rate& rate, int64_t now) {
  if (now - rate.start >= kSecond) {
    rate.start = now;
    rate.used = 0;
  }
}

// One more of `cost` this second? The first always fits, however large, or
// a buffer over a limit would never be shown.
static bool Fits(const Rate& rate, int64_t cost, int64_t cap) {
  return rate.used == 0 || rate.used + cost <= cap;
}

// The gate before any copy; charges the copy when it allows it.
static bool AllowCopy(Impl* c, Surface* s, const ShmBuffer& shm, bool map) {
  const Limits& limits = c->options.limits;
  const int64_t now = g_get_monotonic_time();
  const int64_t bytes = ShmCopyCost(shm);
  ClientState* cs = s->owner;
  for (Rate* rate :
       {&s->copies, &s->maps, &cs->copies, &cs->maps, &cs->copy_bytes})
    Roll(*rate, now);
  // Per client too: a client that makes new surfaces doesn't start over.
  if (!Fits(s->copies, 1, limits.max_copies_per_second) ||
      !Fits(cs->copies, 1, limits.max_client_copies_per_second) ||
      !Fits(cs->copy_bytes, bytes, limits.max_copy_bytes_per_second) ||
      (map && !Fits(s->maps, 1, limits.max_maps_per_second)) ||
      (map && !Fits(cs->maps, 1, limits.max_client_maps_per_second)))
    return false;
  s->copies.used++;
  cs->copies.used++;
  cs->copy_bytes.used += bytes;
  if (map) {
    s->maps.used++;
    cs->maps.used++;
  }
  return true;
}

static void ReleaseBuffer(wl_resource* buffer) {
  if (buffer)
    wl_buffer_send_release(buffer);
}

// ---------------------------------------------------------------------------
// The held buffer

static void StopHolding(Surface* s) {
  if (s->held_listening) {
    wl_list_remove(&s->held_listener.link);
    s->held_listening = false;
  }
  s->held = nullptr;
}

void DropHeld(Surface* s) {
  wl_resource* b = s->held;
  StopHolding(s);
  ReleaseBuffer(b);
}

static void HeldGone(wl_listener* listener, void*) {
  Surface* s = wl_container_of(listener, s, held_listener);
  wl_list_remove(&listener->link);
  s->held_listening = false;
  s->held = nullptr;
}

static void Hold(Impl* c, Surface* s, wl_resource* buffer) {
  DropHeld(s);
  s->held = buffer;
  s->held_listener.notify = HeldGone;
  wl_resource_add_destroy_listener(buffer, &s->held_listener);
  s->held_listening = true;
  EnsureTick(c);
}

// ---------------------------------------------------------------------------
// Views

// Copies the buffer's pixels into a frame and releases it. False (and the
// client disconnected) if the client's memory can't supply them.
static bool Copy(Impl* c,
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
    c->cb.frame(c->cb.data, frame);  // may present it at once
  return true;
}

// Maps the view (if it isn't) and copies `buffer` now; the gate allowed it.
static void Show(Impl* c, Surface* s, wl_resource* buffer) {
  ShmBuffer* shm = ShmBufferFrom(buffer);
  const bool first = !s->mapped;
  s->buf_w = shm->width;
  s->buf_h = shm->height;
  if (first) {
    s->mapped = true;
    c->stack.push_back(s);
    for (wl_resource* o : s->owner->outputs)
      wl_surface_send_enter(s->resource, o);
    if (Callable(c) && c->cb.view_added)
      c->cb.view_added(c->cb.data, s->area, s->view, s->role == Role::Popup);
  }
  ReportMove(c, s);
  if (!Copy(c, s, buffer, *shm))
    return;
  if (first) {
    UpdateKeyboardFocus(c);
    RefreshPointer(c);
  }
}

void ShowCommit(Impl* c, Surface* s, wl_resource* buffer) {
  ShmBuffer* shm = ShmBufferFrom(buffer);
  if ((s->mapped && s->awaiting_present) ||
      !AllowCopy(c, s, *shm, !s->mapped)) {
    Hold(c, s, buffer);  // the previous one (if any) is released
    return;
  }
  // Shown now: a buffer still held from before is older, never shown after.
  DropHeld(s);
  Show(c, s, buffer);
}

// ---------------------------------------------------------------------------
// Cursors

void CursorCommit(Impl* c, Surface* s, wl_resource* buffer) {
  if (!buffer) {
    DropHeld(s);
    ApplyCursor(c, s, nullptr);
    return;
  }
  ShmBuffer* shm = ShmBufferFrom(buffer);
  if (!shm || (int64_t)shm->width * shm->height > kMaxCursorPixels ||
      !CursorWanted(c, s)) {
    ReleaseBuffer(buffer);
    return;
  }
  if (!AllowCopy(c, s, *shm, false)) {
    Hold(c, s, buffer);
    return;
  }
  DropHeld(s);
  ApplyCursor(c, s, shm);
  ReleaseBuffer(buffer);
}

// ---------------------------------------------------------------------------
// The tick

// Copies the held buffer if nothing waits for a present and the gate allows.
static void FlushHeld(Impl* c, Surface* s) {
  if (!s->held || (s->mapped && s->awaiting_present))
    return;
  ShmBuffer* shm = ShmBufferFrom(s->held);
  const bool cursor = s->role == Role::Cursor;
  if (!AllowCopy(c, s, *shm, !cursor && !s->mapped))
    return;
  wl_resource* buffer = s->held;
  StopHolding(s);
  if (cursor) {
    ApplyCursor(c, s, shm);
    ReleaseBuffer(buffer);
  } else {
    Show(c, s, buffer);
  }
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

static gboolean Tick(gpointer data) {
  auto* c = static_cast<Impl*>(data);
  const gint64 now = g_get_monotonic_time();
  bool again = false;
  const std::vector<Surface*> surfaces = c->surfaces;  // Show calls out
  for (Surface* s : surfaces) {
    if (std::find(c->surfaces.begin(), c->surfaces.end(), s) ==
        c->surfaces.end())
      continue;
    if (!s->frames.empty()) {
      // Not presented within 100 ms (a hidden view, a slow texture): the
      // client isn't stalled, but no copy is made for it.
      if (!s->awaiting_present ||
          now - s->awaiting_since > kFrameCallbackTimeout) {
        if (s->awaiting_present)
          s->awaiting_since = now;  // the next release in 100 ms
        SendFrameDone(s);
      } else {
        again = true;
      }
    }
    if (s->held) {
      FlushHeld(c, s);
      if (s->held && !(s->mapped && s->awaiting_present))
        again = true;  // over a limit: tried again next tick
    }
  }
  Flush(c);
  if (again)
    return G_SOURCE_CONTINUE;
  g_source_unref(c->tick_source);
  c->tick_source = nullptr;
  return G_SOURCE_REMOVE;
}

// Frame callbacks go out on a 16 ms tick (a stand-in for vsync), and held
// buffers are retried on it; it runs only while one of them waits.
void EnsureTick(Impl* c) {
  if (c->tick_source || c->dying)
    return;
  c->tick_source = g_timeout_source_new(16);
  g_source_set_callback(c->tick_source, Tick, c, nullptr);
  g_source_attach(c->tick_source, c->context);
}

void ViewPresented(Impl* c, int64_t area, uint32_t view) {
  for (Surface* s : c->surfaces) {
    if (s->view != view || s->area != area || s->role == Role::None)
      continue;
    s->awaiting_present = false;
    // Frame callbacks go out on the next tick; a buffer held meanwhile is
    // copied now, if the limits allow (or on a later tick).
    if (s->held) {
      FlushHeld(c, s);
      if (s->held)
        EnsureTick(c);
      Flush(c);
    }
    return;
  }
}

}  // namespace oc
