// zwp_linux_dmabuf_v1 v4 with feedback: GPU buffers from clients. Started
// from the trial's spike_compositor.cc. Every buffer is untrusted, so before
// a wl_buffer is made:
// - each plane's fd must be a dmabuf (fstatfs), counted against
//   Limits::max_dmabuf_fds from the moment it is added, and closed on every
//   error;
// - planes 0..n-1 only, each set once, n the plane count of the format and
//   modifier, which must be a pair we offered (implicit modifiers aren't);
// - the size within max_buffer_side and BufferPixelLimit; every plane's
//   offset and stride inside its dmabuf, and the first plane's rows too;
// - no flags (y-inverted or interlaced buffers aren't read back).
// A request that breaks one is a protocol error: that client is dropped.
// Pixels are never mapped here: they are read back on the GPU worker
// (oc_gpu.cc) or imported by the embedder.
#include <drm_fourcc.h>
#include <fcntl.h>
#include <glib-unix.h>
#include <linux/magic.h>
#include <sys/mman.h>
#include <sys/vfs.h>
#include <unistd.h>

#include <cerrno>
#include <cinttypes>
#include <cstring>

#include "linux-dmabuf-v1-server-protocol.h"
#include "oc_compositor_internal.h"

namespace oc {

namespace {

struct Params {
  ClientState* owner = nullptr;
  std::shared_ptr<Dmabuf> dmabuf = std::make_shared<Dmabuf>();
  bool set[4] = {false, false, false, false};
  int fds = 0;  // counted in owner->dmabuf_fds until a buffer takes them
  bool used = false;
};

Params* ParamsOf(wl_resource* r) {
  return static_cast<Params*>(wl_resource_get_user_data(r));
}

void ParamsDestroyed(wl_resource* r) {
  Params* p = ParamsOf(r);
  p->owner->dmabuf_fds -= p->fds;
  delete p;  // its Dmabuf (if no buffer took it) closes the fds
}

void BufferDestroyed(wl_resource* r) {
  auto* b = static_cast<DmabufBuffer*>(wl_resource_get_user_data(r));
  b->owner->buffers--;
  b->owner->dmabuf_fds -= b->fds;
  delete b;  // the fds close when no frame or read-back holds the Dmabuf
}
const struct wl_buffer_interface kBufferImpl = {ResourceDestroy};

bool IsDmabuf(int fd) {
  struct statfs fs;
  return fstatfs(fd, &fs) == 0 && fs.f_type == DMA_BUF_MAGIC;
}

void ParamsAdd(wl_client*,
               wl_resource* r,
               int32_t fd,
               uint32_t plane,
               uint32_t offset,
               uint32_t stride,
               uint32_t modifier_hi,
               uint32_t modifier_lo) {
  Params* p = ParamsOf(r);
  ClientState* cs = p->owner;
  if (p->used) {
    close(fd);
    wl_resource_post_error(r, ZWP_LINUX_BUFFER_PARAMS_V1_ERROR_ALREADY_USED,
                           "params already used");
    return;
  }
  if (plane >= 4) {
    close(fd);
    wl_resource_post_error(r, ZWP_LINUX_BUFFER_PARAMS_V1_ERROR_PLANE_IDX,
                           "plane %u", plane);
    return;
  }
  if (p->set[plane]) {
    close(fd);
    wl_resource_post_error(r, ZWP_LINUX_BUFFER_PARAMS_V1_ERROR_PLANE_SET,
                           "plane %u set twice", plane);
    return;
  }
  const uint64_t modifier = ((uint64_t)modifier_hi << 32) | modifier_lo;
  for (int i = 0; i < 4; i++)
    if (p->set[i] && p->dmabuf->modifier != modifier) {
      close(fd);
      wl_resource_post_error(r, ZWP_LINUX_BUFFER_PARAMS_V1_ERROR_INVALID_FORMAT,
                             "planes with different modifiers");
      return;
    }
  if (!IsDmabuf(fd)) {
    close(fd);
    KillClient(cs, "a GPU buffer plane that isn't a dmabuf");
    return;
  }
  if (cs->dmabuf_fds >= cs->c->options.limits.max_dmabuf_fds) {
    close(fd);
    KillClient(cs, "too many dmabuf files");
    return;
  }
  cs->dmabuf_fds++;
  p->fds++;
  p->set[plane] = true;
  p->dmabuf->fds[plane] = fd;
  p->dmabuf->offsets[plane] = offset;
  p->dmabuf->strides[plane] = stride;
  p->dmabuf->modifier = modifier;
}

// Checks what `create` asks for; posts the error and returns false if it
// breaks a rule.
bool Valid(wl_resource* r,
           Params* p,
           int32_t width,
           int32_t height,
           uint32_t format,
           uint32_t flags) {
  Impl* c = p->owner->c;
  const Limits& limits = c->options.limits;
  if (p->used) {
    wl_resource_post_error(r, ZWP_LINUX_BUFFER_PARAMS_V1_ERROR_ALREADY_USED,
                           "params already used");
    return false;
  }
  int planes = 0;
  while (planes < 4 && p->set[planes])
    planes++;
  for (int i = planes; i < 4; i++)
    if (p->set[i]) {
      wl_resource_post_error(r, ZWP_LINUX_BUFFER_PARAMS_V1_ERROR_INCOMPLETE,
                             "plane %d without plane %d", i, planes);
      return false;
    }
  if (planes == 0) {
    wl_resource_post_error(r, ZWP_LINUX_BUFFER_PARAMS_V1_ERROR_INCOMPLETE,
                           "no planes");
    return false;
  }
  if (width <= 0 || height <= 0 || width > limits.max_buffer_side ||
      height > limits.max_buffer_side ||
      (int64_t)width * height > BufferPixelLimit(p->owner)) {
    wl_resource_post_error(
        r, ZWP_LINUX_BUFFER_PARAMS_V1_ERROR_INVALID_DIMENSIONS,
        "a %dx%d GPU buffer is over the limits", width, height);
    return false;
  }
  if (width > c->gpu->max_size() || height > c->gpu->max_size()) {
    wl_resource_post_error(
        r, ZWP_LINUX_BUFFER_PARAMS_V1_ERROR_INVALID_DIMENSIONS,
        "a %dx%d GPU buffer is larger than the GPU's textures (%d)", width,
        height, c->gpu->max_size());
    return false;
  }
  const GpuFormat* f = c->gpu->Find(format, p->dmabuf->modifier);
  if (!f || flags != 0) {
    wl_resource_post_error(r, ZWP_LINUX_BUFFER_PARAMS_V1_ERROR_INVALID_FORMAT,
                           "format 0x%x, modifier 0x%" PRIx64
                           ", flags %u: not offered",
                           format, p->dmabuf->modifier, flags);
    return false;
  }
  if (planes != f->planes) {
    wl_resource_post_error(r, ZWP_LINUX_BUFFER_PARAMS_V1_ERROR_INCOMPLETE,
                           "%d planes, not %d", planes, f->planes);
    return false;
  }
  for (int i = 0; i < planes; i++) {
    const off_t size = lseek(p->dmabuf->fds[i], 0, SEEK_END);
    const uint64_t offset = p->dmabuf->offsets[i];
    const uint64_t stride = p->dmabuf->strides[i];
    // The first plane holds every row of 4-byte pixels (our formats); for
    // tiled layouts this is a lower bound only (tiles pad the rows).
    const uint64_t end = i == 0 ? offset + stride * (uint64_t)(height - 1) +
                                      (uint64_t)width * 4
                                : offset + stride;
    if (size <= 0 || stride == 0 || offset >= (uint64_t)size ||
        end > (uint64_t)size || (i == 0 && stride < (uint64_t)width * 4)) {
      wl_resource_post_error(r, ZWP_LINUX_BUFFER_PARAMS_V1_ERROR_OUT_OF_BOUNDS,
                             "plane %d: offset %" PRIu64 ", stride %" PRIu64
                             " outside its %lld bytes",
                             i, offset, stride, (long long)size);
      return false;
    }
  }
  if (p->owner->buffers >= limits.max_buffers) {
    KillClient(p->owner, "too many buffers");
    return false;
  }
  return true;
}

// Makes the wl_buffer (id 0: a new server-side object, for `created`).
wl_resource* MakeBuffer(wl_client* client,
                        Params* p,
                        uint32_t id,
                        int32_t width,
                        int32_t height,
                        uint32_t format) {
  wl_resource* b = wl_resource_create(client, &wl_buffer_interface, 1, id);
  if (!b) {
    wl_client_post_no_memory(client);
    return nullptr;
  }
  int planes = 0;
  while (planes < 4 && p->set[planes])
    planes++;
  p->dmabuf->width = width;
  p->dmabuf->height = height;
  p->dmabuf->format = format;
  p->dmabuf->n_planes = planes;
  auto* buffer = new DmabufBuffer();
  buffer->dmabuf = std::move(p->dmabuf);
  buffer->owner = p->owner;
  buffer->fds = p->fds;  // the count moves with the files
  p->fds = 0;
  p->used = true;
  p->owner->buffers++;
  wl_resource_set_implementation(b, &kBufferImpl, buffer, BufferDestroyed);
  return b;
}

void ParamsCreate(wl_client* client,
                  wl_resource* r,
                  int32_t width,
                  int32_t height,
                  uint32_t format,
                  uint32_t flags) {
  Params* p = ParamsOf(r);
  if (!Valid(r, p, width, height, format, flags))
    return;
  if (wl_resource* b = MakeBuffer(client, p, 0, width, height, format))
    zwp_linux_buffer_params_v1_send_created(r, b);
}

void ParamsCreateImmed(wl_client* client,
                       wl_resource* r,
                       uint32_t id,
                       int32_t width,
                       int32_t height,
                       uint32_t format,
                       uint32_t flags) {
  Params* p = ParamsOf(r);
  if (!Valid(r, p, width, height, format, flags))
    return;
  MakeBuffer(client, p, id, width, height, format);
}

const struct zwp_linux_buffer_params_v1_interface kParamsImpl = {
    ResourceDestroy, ParamsAdd, ParamsCreate, ParamsCreateImmed};

// ---------------------------------------------------------------------------
// Feedback: one tranche on the render node, every pair we offer.

void SendFeedback(Impl* c, wl_resource* f) {
  zwp_linux_dmabuf_feedback_v1_send_format_table(f, c->format_table_fd,
                                                 (uint32_t)c->format_table_size);
  dev_t dev = c->gpu->device();
  wl_array device;
  wl_array_init(&device);
  if (void* slot = wl_array_add(&device, sizeof(dev_t)))
    memcpy(slot, &dev, sizeof(dev_t));
  zwp_linux_dmabuf_feedback_v1_send_main_device(f, &device);
  zwp_linux_dmabuf_feedback_v1_send_tranche_target_device(f, &device);
  wl_array_release(&device);
  wl_array indices;
  wl_array_init(&indices);
  for (size_t i = 0; i < c->gpu->formats().size(); i++)
    if (auto* slot =
            static_cast<uint16_t*>(wl_array_add(&indices, sizeof(uint16_t))))
      *slot = (uint16_t)i;
  zwp_linux_dmabuf_feedback_v1_send_tranche_formats(f, &indices);
  wl_array_release(&indices);
  zwp_linux_dmabuf_feedback_v1_send_tranche_flags(f, 0);
  zwp_linux_dmabuf_feedback_v1_send_tranche_done(f);
  zwp_linux_dmabuf_feedback_v1_send_done(f);
}

const struct zwp_linux_dmabuf_feedback_v1_interface kFeedbackImpl = {
    ResourceDestroy};

void GetFeedback(wl_client* client, wl_resource* r, uint32_t id) {
  ClientState* cs = ClientOfResource(r);
  wl_resource* f =
      wl_resource_create(client, &zwp_linux_dmabuf_feedback_v1_interface,
                         wl_resource_get_version(r), id);
  if (!f) {
    wl_client_post_no_memory(client);
    return;
  }
  wl_resource_set_implementation(f, &kFeedbackImpl, cs, nullptr);
  SendFeedback(cs->c, f);
}

void GetSurfaceFeedback(wl_client* client,
                        wl_resource* r,
                        uint32_t id,
                        wl_resource*) {
  GetFeedback(client, r, id);  // one GPU: the same for every surface
}

void CreateParams(wl_client* client, wl_resource* r, uint32_t id) {
  ClientState* cs = ClientOfResource(r);
  wl_resource* res =
      wl_resource_create(client, &zwp_linux_buffer_params_v1_interface,
                         wl_resource_get_version(r), id);
  if (!res) {
    wl_client_post_no_memory(client);
    return;
  }
  auto* p = new Params();
  p->owner = cs;
  wl_resource_set_implementation(res, &kParamsImpl, p, ParamsDestroyed);
}

const struct zwp_linux_dmabuf_v1_interface kDmabufImpl = {
    ResourceDestroy, CreateParams, GetFeedback, GetSurfaceFeedback};

void BindDmabuf(wl_client* client, void* data, uint32_t version, uint32_t id) {
  wl_resource* r = BindResource(client, data, &zwp_linux_dmabuf_v1_interface,
                                version, id, &kDmabufImpl);
  if (!r || version >= 4)
    return;  // v4 clients read the feedback
  Impl* c = static_cast<Impl*>(data);
  for (const GpuFormat& f : c->gpu->formats()) {
    if (version >= 3)
      zwp_linux_dmabuf_v1_send_modifier(r, f.format, f.modifier >> 32,
                                        f.modifier & 0xffffffff);
    else if (f.modifier == DRM_FORMAT_MOD_LINEAR)
      zwp_linux_dmabuf_v1_send_format(r, f.format);
  }
}

// The format table: a sealed memfd, so no client can change what the
// others read.
bool MakeFormatTable(Impl* c) {
  struct Entry {
    uint32_t format, pad;
    uint64_t modifier;
  };
  std::vector<Entry> table;
  for (const GpuFormat& f : c->gpu->formats())
    table.push_back({f.format, 0, f.modifier});
  const size_t size = table.size() * sizeof(Entry);
  int fd = memfd_create("oc-dmabuf-formats", MFD_CLOEXEC | MFD_ALLOW_SEALING);
  if (fd < 0)
    return false;
  if (write(fd, table.data(), size) != (ssize_t)size ||
      fcntl(fd, F_ADD_SEALS,
            F_SEAL_SHRINK | F_SEAL_GROW | F_SEAL_WRITE | F_SEAL_SEAL) != 0) {
    close(fd);
    return false;
  }
  c->format_table_fd = fd;
  c->format_table_size = size;
  return true;
}

gboolean GpuResults(gint, GIOCondition, gpointer data) {
  ReadBacksDone(static_cast<Impl*>(data));
  return G_SOURCE_CONTINUE;
}

}  // namespace

DmabufBuffer* DmabufBufferFrom(wl_resource* buffer) {
  if (!buffer ||
      !wl_resource_instance_of(buffer, &wl_buffer_interface, &kBufferImpl))
    return nullptr;
  return static_cast<DmabufBuffer*>(wl_resource_get_user_data(buffer));
}

void CreateDmabufGlobal(Impl* c) {
  const Options& o = c->options;
  if (!o.gpu) {
    c->gpu_why = "GPU buffers are off";
    return;
  }
  if (o.render_node.empty()) {
    c->gpu_why = "no render node";
    return;
  }
  std::string error;
  c->gpu = Gpu::Open(o.render_node, !o.embedder_imports, &error);
  if (!c->gpu) {
    c->gpu_why = error;
    OC_LOG("no GPU buffers: %s", error.c_str());
    return;
  }
  if (!MakeFormatTable(c)) {
    c->gpu_why = std::string("no format table: ") + strerror(errno);
    c->gpu.reset();
    return;
  }
  c->gpu_source = g_unix_fd_source_new(c->gpu->wake_fd(), G_IO_IN);
  g_source_set_callback(c->gpu_source, (GSourceFunc)(void*)GpuResults, c,
                        nullptr);
  g_source_attach(c->gpu_source, c->context);
  wl_global_create(c->display, &zwp_linux_dmabuf_v1_interface, 4, c,
                   BindDmabuf);
  OC_LOG("GPU buffers on %s (%s): %zu format and modifier pairs, %s; "
         "%d pixels at most a side; GPU resets %s",
         o.render_node.c_str(), c->gpu->renderer().c_str(),
         c->gpu->formats().size(),
         o.embedder_imports ? "imported by the embedder" : "read back",
         c->gpu->max_size(),
         c->gpu->sees_resets() ? "seen" : "not seen (no robust context)");
}

void FreeDmabuf(Impl* c) {
  if (c->gpu_source) {
    g_source_destroy(c->gpu_source);
    g_source_unref(c->gpu_source);
    c->gpu_source = nullptr;
  }
  c->gpu.reset();  // stops the worker
  if (c->format_table_fd >= 0)
    close(c->format_table_fd);
  c->format_table_fd = -1;
}

bool Compositor::gpu_buffers(std::string* why) const {
  const Impl* c = impl_.get();
  if (why)
    *why = c->gpu ? "" : c->gpu_why;
  return c->gpu != nullptr;
}

void Compositor::stop_embedder_imports() {
  Impl* c = impl_.get();
  if (!c->options.embedder_imports)
    return;
  // The formats offered are those the embedder could sample, a subset of
  // what the read-back samples (Gpu::Open with `external` false), so every
  // buffer made for them can be read back.
  c->options.embedder_imports = false;
  OC_LOG("dmabufs are read back from now on: the embedder can't import them");
}

}  // namespace oc
