// Our own wl_shm, in place of libwayland's (wl_display_init_shm), because:
// - a pool's size is capped (Limits::max_shm_bytes), and so is a buffer's
//   pixel count (Limits::max_buffer_pixels), when they are made;
// - the pool's file is never mapped: pixels are copied with pread(), so a
//   client that shrinks its file can't raise SIGBUS in the app;
// - only memory files (memfd, tmpfs) are taken, so a read never blocks.
#include <linux/magic.h>
#include <sys/stat.h>
#include <sys/vfs.h>
#include <unistd.h>

#include <cerrno>

#include "oc_compositor_internal.h"

namespace oc {

struct Pool {
  int fd = -1;
  int64_t size = 0;
  int64_t max_bytes = 0;
  int64_t max_buffer_pixels = 0;
  int refs = 1;  // the pool resource and each of its buffers
};

static void Unref(Pool* pool) {
  if (--pool->refs > 0)
    return;
  close(pool->fd);
  delete pool;
}

static void BufferDestroyed(wl_resource* r) {
  auto* b = static_cast<ShmBuffer*>(wl_resource_get_user_data(r));
  Unref(b->pool);
  delete b;
}
static const struct wl_buffer_interface kShmBufferImpl = {ResourceDestroy};

ShmBuffer* ShmBufferFrom(wl_resource* buffer) {
  if (!buffer ||
      !wl_resource_instance_of(buffer, &wl_buffer_interface, &kShmBufferImpl))
    return nullptr;
  return static_cast<ShmBuffer*>(wl_resource_get_user_data(buffer));
}

bool ReadShmPixels(const ShmBuffer& b, std::vector<uint8_t>* rgba) {
  const size_t row = (size_t)b.width * 4;
  const size_t span = (size_t)b.stride * (b.height - 1) + row;
  std::vector<uint8_t> raw(span);
  size_t got = 0;
  while (got < span) {
    ssize_t n = pread(b.pool->fd, raw.data() + got, span - got,
                      (off_t)(b.offset + got));
    if (n < 0 && errno == EINTR)
      continue;
    if (n <= 0)
      return false;  // the file is shorter than the pool now
    got += n;
  }
  rgba->resize(row * b.height);
  const bool opaque = b.format == WL_SHM_FORMAT_XRGB8888;
  for (int y = 0; y < b.height; y++) {
    const uint8_t* in = raw.data() + (size_t)y * b.stride;
    uint8_t* out = rgba->data() + (size_t)y * row;
    for (int x = 0; x < b.width; x++) {  // BGRA in memory -> RGBA
      out[x * 4 + 0] = in[x * 4 + 2];
      out[x * 4 + 1] = in[x * 4 + 1];
      out[x * 4 + 2] = in[x * 4 + 0];
      out[x * 4 + 3] = opaque ? 255 : in[x * 4 + 3];
    }
  }
  return true;
}

static Pool* PoolOf(wl_resource* r) {
  return static_cast<Pool*>(wl_resource_get_user_data(r));
}

static void PoolCreateBuffer(wl_client* client,
                             wl_resource* r,
                             uint32_t id,
                             int32_t offset,
                             int32_t width,
                             int32_t height,
                             int32_t stride,
                             uint32_t format) {
  Pool* pool = PoolOf(r);
  if (format != WL_SHM_FORMAT_ARGB8888 && format != WL_SHM_FORMAT_XRGB8888) {
    wl_resource_post_error(r, WL_SHM_ERROR_INVALID_FORMAT, "bad format");
    return;
  }
  if (offset < 0 || width <= 0 || height <= 0 ||
      (int64_t)stride < (int64_t)width * 4 ||
      (int64_t)offset + (int64_t)stride * (height - 1) + (int64_t)width * 4 >
          pool->size) {
    wl_resource_post_error(r, WL_SHM_ERROR_INVALID_STRIDE,
                           "the buffer doesn't fit its pool");
    return;
  }
  if ((int64_t)width * height > pool->max_buffer_pixels) {
    wl_resource_post_error(r, WL_SHM_ERROR_INVALID_STRIDE,
                           "a %dx%d buffer is over the pixel limit", width,
                           height);
    return;
  }
  wl_resource* b = wl_resource_create(client, &wl_buffer_interface, 1, id);
  if (!b) {
    wl_client_post_no_memory(client);
    return;
  }
  auto* buffer = new ShmBuffer();
  buffer->width = width;
  buffer->height = height;
  buffer->stride = stride;
  buffer->offset = offset;
  buffer->format = format;
  buffer->pool = pool;
  pool->refs++;
  wl_resource_set_implementation(b, &kShmBufferImpl, buffer, BufferDestroyed);
}

// The pool's file must be memory and at least `size` long.
static bool UsableFile(int fd, int64_t size, const char** why) {
  struct statfs fs;
  struct stat st;
  if (fstatfs(fd, &fs) != 0 || fstat(fd, &st) != 0 || !S_ISREG(st.st_mode)) {
    *why = "the pool isn't a file";
    return false;
  }
  if (fs.f_type != TMPFS_MAGIC && fs.f_type != HUGETLBFS_MAGIC) {
    *why = "the pool isn't in memory (memfd or tmpfs)";
    return false;
  }
  if ((int64_t)st.st_size < size) {
    *why = "the pool is larger than its file";
    return false;
  }
  return true;
}

static void PoolResize(wl_client*, wl_resource* r, int32_t size) {
  Pool* pool = PoolOf(r);
  const char* why = nullptr;
  if (size < pool->size) {
    wl_resource_post_error(r, WL_SHM_ERROR_INVALID_STRIDE,
                           "a pool can't shrink");
    return;
  }
  if (size > pool->max_bytes) {
    wl_resource_post_error(r, WL_SHM_ERROR_INVALID_FD,
                           "the pool is over the size limit");
    return;
  }
  if (!UsableFile(pool->fd, size, &why)) {
    wl_resource_post_error(r, WL_SHM_ERROR_INVALID_FD, "%s", why);
    return;
  }
  pool->size = size;
}

static const struct wl_shm_pool_interface kPoolImpl = {
    PoolCreateBuffer, ResourceDestroy, PoolResize};

static void ShmCreatePool(wl_client* client,
                          wl_resource* r,
                          uint32_t id,
                          int32_t fd,
                          int32_t size) {
  ClientState* cs = ClientOfResource(r);
  const Limits& limits = cs->c->options.limits;
  const char* why = nullptr;
  if (size <= 0 || size > limits.max_shm_bytes) {
    close(fd);
    wl_resource_post_error(r, WL_SHM_ERROR_INVALID_FD,
                           "a pool of %d bytes is over the size limit", size);
    return;
  }
  if (!UsableFile(fd, size, &why)) {
    close(fd);
    wl_resource_post_error(r, WL_SHM_ERROR_INVALID_FD, "%s", why);
    return;
  }
  wl_resource* res = wl_resource_create(client, &wl_shm_pool_interface, 1, id);
  if (!res) {
    close(fd);
    wl_client_post_no_memory(client);
    return;
  }
  auto* pool = new Pool();
  pool->fd = fd;
  pool->size = size;
  pool->max_bytes = limits.max_shm_bytes;
  pool->max_buffer_pixels = limits.max_buffer_pixels;
  wl_resource_set_implementation(res, &kPoolImpl, pool,
                                 [](wl_resource* p) { Unref(PoolOf(p)); });
}

static const struct wl_shm_interface kShmImpl = {ShmCreatePool};

static void BindShm(wl_client* client,
                    void* data,
                    uint32_t version,
                    uint32_t id) {
  auto* c = static_cast<Impl*>(data);
  ClientState* cs = nullptr;
  for (auto& [cid, state] : c->clients)
    if (state->client == client)
      cs = state;
  if (!cs) {
    wl_client_post_implementation_error(client, "unknown client");
    return;
  }
  wl_resource* r = wl_resource_create(client, &wl_shm_interface, version, id);
  if (!r) {
    wl_client_post_no_memory(client);
    return;
  }
  wl_resource_set_implementation(r, &kShmImpl, cs, nullptr);
  wl_shm_send_format(r, WL_SHM_FORMAT_ARGB8888);
  wl_shm_send_format(r, WL_SHM_FORMAT_XRGB8888);
}

void CreateShmGlobal(Impl* c) {
  wl_global_create(c->display, &wl_shm_interface, 1, c, BindShm);
}

}  // namespace oc
