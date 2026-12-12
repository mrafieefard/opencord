// Copies to the embedder: the only path from a client's buffer to a Frame or
// a cursor image, and how they are paced.
//
// - A mapped view is copied again only after the embedder presented its last
//   frame (view_presented). Until then the newest buffer is held, and the one
//   it replaces released. Frame callbacks are released after 100 ms even if
//   nothing is presented (the client isn't stalled), but that doesn't allow a
//   copy.
// - Every copy passes one gate: copies and maps per surface and per client
//   per second, and their cost in bytes per client and for every client
//   together per second (Limits). Past them the buffer is held, and the
//   16 ms tick copies it when the second is over. Nothing is dropped and no
//   client is cut off for it.
// - Reads cost pixels, never strides (ReadShmPixels); rows read one by one
//   are charged at least 4 KiB each (ShmCopyCost).
// - A dmabuf is given to the embedder to import (kept until the frame after
//   it is presented), or read back on the GPU worker: the view waits as if
//   its frame weren't presented, and the pixels come back on this context
//   (ReadBacksDone), as one frame. A read-back costs width*height*4 bytes.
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

// What showing `buffer` costs against the byte budgets.
static int64_t CopyCost(Impl* c, wl_resource* buffer) {
  if (ShmBuffer* shm = ShmBufferFrom(buffer))
    return ShmCopyCost(*shm);
  if (DmabufBuffer* d = DmabufBufferFrom(buffer))
    return c->options.embedder_imports
               ? 0  // the embedder's import copies nothing here
               : (int64_t)d->dmabuf->width * d->dmabuf->height * 4;
  return 0;
}

// The gate before any copy; charges the copy when it allows it.
static bool AllowCopy(Impl* c, Surface* s, int64_t bytes, bool map) {
  const Limits& limits = c->options.limits;
  const int64_t now = g_get_monotonic_time();
  ClientState* cs = s->owner;
  for (Rate* rate : {&s->copies, &s->maps, &cs->copies, &cs->maps,
                     &cs->copy_bytes, &c->copy_bytes})
    Roll(*rate, now);
  // Per client too: a client that makes new surfaces doesn't start over.
  if (!Fits(s->copies, 1, limits.max_copies_per_second) ||
      !Fits(cs->copies, 1, limits.max_client_copies_per_second) ||
      !Fits(cs->copy_bytes, bytes, limits.max_copy_bytes_per_second) ||
      !Fits(c->copy_bytes, bytes, limits.max_total_copy_bytes_per_second) ||
      (map && !Fits(s->maps, 1, limits.max_maps_per_second)) ||
      (map && !Fits(cs->maps, 1, limits.max_client_maps_per_second)))
    return false;
  s->copies.used++;
  cs->copies.used++;
  cs->copy_bytes.used += bytes;
  c->copy_bytes.used += bytes;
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
// Buffers kept for a read-back or by the embedder

static void RefGone(wl_listener* listener, void*) {
  BufferRef* ref = wl_container_of(listener, ref, listener);
  wl_list_remove(&listener->link);
  ref->listening = false;
  ref->buffer = nullptr;
}

wl_resource* RefTake(BufferRef* ref) {
  wl_resource* b = ref->buffer;
  if (ref->listening) {
    wl_list_remove(&ref->listener.link);
    ref->listening = false;
  }
  ref->buffer = nullptr;
  return b;
}

void RefSet(BufferRef* ref, wl_resource* buffer) {
  RefTake(ref);
  if (!buffer)
    return;
  ref->buffer = buffer;
  ref->listener.notify = RefGone;
  wl_resource_add_destroy_listener(buffer, &ref->listener);
  ref->listening = true;
}

void RefRelease(BufferRef* ref) {
  ReleaseBuffer(RefTake(ref));
}

// A new frame goes to the embedder: the dmabuf it showed is released once
// that frame is presented (it may draw the old one until then).
static void Retire(Surface* s) {
  if (!s->displayed.buffer)
    return;
  if (s->retiring.buffer != s->displayed.buffer)
    RefRelease(&s->retiring);
  RefSet(&s->retiring, RefTake(&s->displayed));
}

void ForgetFrames(Surface* s) {
  // Not started: never done. Started: its result still counts against the
  // client (ReadBacksDone), but no frame is made of it.
  if (s->read_job && s->c->gpu)
    s->c->gpu->Cancel(s->read_job);
  s->read_job = 0;
  RefRelease(&s->reading);
  if (s->retiring.buffer == s->displayed.buffer)
    RefTake(&s->retiring);
  RefRelease(&s->retiring);
  RefRelease(&s->displayed);
}

// ---------------------------------------------------------------------------
// Views

static std::shared_ptr<Frame> NewFrame(Surface* s, const char* kind) {
  auto frame = std::make_shared<Frame>();
  frame->area = s->area;
  frame->view = s->view;
  frame->scale = s->scale;
  frame->kind = kind;
  frame->committed_at = g_get_monotonic_time();
  return frame;
}

// Gives `frame` to the embedder; the view then waits for its present.
// `shown` is the dmabuf the embedder imports (kept until the next frame's
// present), or null.
static void Deliver(Impl* c,
                    Surface* s,
                    std::shared_ptr<Frame> frame,
                    wl_resource* shown = nullptr) {
  Retire(s);
  RefSet(&s->displayed, shown);
  s->awaiting_present = true;
  s->awaiting_since = g_get_monotonic_time();
  if (Callable(c) && c->cb.frame)
    c->cb.frame(c->cb.data, std::move(frame));  // may present it at once
}

// Copies the shared-memory buffer's pixels into a frame and releases it.
// False (and the client disconnected) if its memory can't supply them.
static bool CopyShm(Impl* c,
                    Surface* s,
                    wl_resource* buffer,
                    const ShmBuffer& shm) {
  auto frame = NewFrame(s, "shm");
  frame->width = shm.width;
  frame->height = shm.height;
  if (!ReadShmPixels(shm, &frame->pixels)) {
    KillClient(s->owner, "a buffer outside its pool's memory");
    return false;
  }
  frame->has_pixels = true;
  ReleaseBuffer(buffer);  // copied: the client may reuse it now
  Deliver(c, s, std::move(frame));
  return true;
}

// A dmabuf: to the embedder to import, or to the GPU worker to read back.
static void ShowDmabuf(Impl* c,
                       Surface* s,
                       wl_resource* buffer,
                       const DmabufBuffer& d) {
  if (c->options.embedder_imports) {
    auto frame = NewFrame(s, "dmabuf");
    frame->width = d.dmabuf->width;
    frame->height = d.dmabuf->height;
    frame->dmabuf = d.dmabuf;
    Deliver(c, s, std::move(frame), buffer);
    return;
  }
  // Waits as if its frame weren't presented, so nothing newer is read back
  // or copied meanwhile (and frame callbacks still go out after 100 ms).
  s->read_job = c->gpu->ReadBack(d.dmabuf, s->owner->id);
  RefSet(&s->reading, buffer);
  s->awaiting_present = true;
  s->awaiting_since = g_get_monotonic_time();
}

// Maps the view (if it isn't) and shows `buffer` now; the gate allowed it.
static void Show(Impl* c, Surface* s, wl_resource* buffer) {
  ShmBuffer* shm = ShmBufferFrom(buffer);
  DmabufBuffer* dmabuf = shm ? nullptr : DmabufBufferFrom(buffer);
  const bool first = !s->mapped;
  s->buf_w = shm ? shm->width : dmabuf->dmabuf->width;
  s->buf_h = shm ? shm->height : dmabuf->dmabuf->height;
  if (first) {
    s->mapped = true;
    c->stack.push_back(s);
    for (wl_resource* o : s->owner->outputs)
      wl_surface_send_enter(s->resource, o);
    if (Callable(c) && c->cb.view_added)
      c->cb.view_added(c->cb.data, s->area, s->view, s->role == Role::Popup);
  }
  ReportMove(c, s);
  if (shm) {
    if (!CopyShm(c, s, buffer, *shm))
      return;
  } else {
    ShowDmabuf(c, s, buffer, *dmabuf);
  }
  if (first) {
    UpdateKeyboardFocus(c);
    RefreshPointer(c);
  }
}

void ShowCommit(Impl* c, Surface* s, wl_resource* buffer) {
  if ((s->mapped && s->awaiting_present) ||
      !AllowCopy(c, s, CopyCost(c, buffer), !s->mapped)) {
    Hold(c, s, buffer);  // the previous one (if any) is released
    return;
  }
  // Shown now: a buffer still held from before is older, never shown after.
  DropHeld(s);
  Show(c, s, buffer);
}

// What a read-back says about its client, whatever became of the surface
// (unmapped, remapped or destroyed meanwhile: all the client's to choose):
// a buffer the GPU can't read, or a reset the driver blames on it, drops
// the client; other resets are counted, and a client meeting
// max_gpu_resets_in_a_row of them goes (each one disturbs the whole
// machine); a read-back that works starts the count again. True if the
// client was dropped.
static bool AnswerFor(Impl* c, const ReadBackResult& r) {
  auto it = c->clients.find(r.client);
  ClientState* cs = it == c->clients.end() ? nullptr : it->second;
  if (!r.ok)
    OC_LOG("read-back of a %dx%d GPU buffer failed: %s", r.width, r.height,
           r.error.c_str());
  if (!cs || cs->gone || !cs->client)
    return true;
  if (r.ok) {
    cs->gpu_resets = 0;
    return false;
  }
  if (r.buffer_fault) {
    KillClient(cs, "a GPU buffer that can't be read back");
    return true;
  }
  if (r.reset &&
      ++cs->gpu_resets >= c->options.limits.max_gpu_resets_in_a_row) {
    KillClient(cs, "its GPU buffers' read-backs keep resetting the GPU");
    return true;
  }
  return false;
}

// Read-backs done: first answered for by their client (AnswerFor); then
// each becomes its view's frame, if the view still waits for that job.
void ReadBacksDone(Impl* c) {
  if (!c->gpu)
    return;
  for (ReadBackResult& r : c->gpu->TakeResults()) {
    if (AnswerFor(c, r)) {
      c->gpu->CancelClient(r.client);  // dropped: nothing more of it is read
      continue;
    }
    Surface* s = nullptr;
    for (Surface* candidate : c->surfaces)
      if (candidate->read_job == r.job)
        s = candidate;
    if (!s || !Alive(s))
      continue;  // forgotten: its buffer was released then
    s->read_job = 0;
    wl_resource* buffer = RefTake(&s->reading);
    if (!r.ok) {
      // Ours or the GPU's (a reset, a failed read), not the client's: its
      // frame is dropped and the view takes the next one. Nothing was given
      // to present, and the frame before was presented when this began.
      ReleaseBuffer(buffer);
      s->awaiting_present = false;
      EnsureTick(c);  // its frame callbacks, and a buffer held meanwhile
      continue;
    }
    auto frame = NewFrame(s, "dmabuf");
    frame->width = r.width;
    frame->height = r.height;
    frame->pixels = std::move(r.pixels);
    frame->has_pixels = true;
    ReleaseBuffer(buffer);  // read: the client may reuse it now
    Deliver(c, s, std::move(frame));
  }
  Flush(c);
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
  if (!AllowCopy(c, s, ShmCopyCost(*shm), false)) {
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
  const bool cursor = s->role == Role::Cursor;
  if (!AllowCopy(c, s, CopyCost(c, s->held), !cursor && !s->mapped))
    return;
  wl_resource* buffer = s->held;
  StopHolding(s);
  if (cursor) {
    ApplyCursor(c, s, ShmBufferFrom(buffer));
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
    // The frame before the one presented: the embedder no longer draws it.
    if (s->retiring.buffer != s->displayed.buffer)
      RefRelease(&s->retiring);
    else
      RefTake(&s->retiring);
    if (s->read_job)
      return;  // its next frame isn't given yet: nothing to present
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
