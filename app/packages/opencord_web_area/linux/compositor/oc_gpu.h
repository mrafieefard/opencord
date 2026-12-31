// GPU buffers for the plugin pages' compositor (Linux, experimental): which
// render node to use, the dmabuf formats offered on it, and reading dmabuf
// frames back to pixels on a worker thread.
//
// The two free functions are for the embedder; `Gpu` is the compositor's own
// (oc_dmabuf.cc, oc_frames.cc). No EGL, GBM or GTK types in this header.
#pragma once

#include <stdint.h>
#include <sys/types.h>

#include <memory>
#include <string>
#include <vector>

namespace oc {

struct Dmabuf;

// The render node (/dev/dri/renderD*) the EGL display draws on, from
// EGL_EXT_device_query and EGL_EXT_device_drm_render_node (or the device's
// primary node, EGL_EXT_device_drm, mapped to its render node); "" when there
// is none (no EGL device, a software renderer, null).
std::string render_node_of_egl_display(void* egl_display);

// Every render node of the machine, in libdrm's order (empty if none).
std::vector<std::string> render_nodes();

// ---------------------------------------------------------------------------
// The compositor's side

// A format and modifier pair offered to clients, and its plane count.
struct GpuFormat {
  uint32_t format = 0;  // DRM fourcc
  uint64_t modifier = 0;
  int planes = 1;
};

// One read-back done: pixels are RGBA8, top row first, width*4 a row.
struct ReadBackResult {
  uint64_t job = 0;
  int client = 0;  // whose buffer it was (ReadBack's `client`)
  bool ok = false;
  std::string error;  // why it failed
  // The failure is the buffer's (the driver won't import or sample it): its
  // client is dropped. So is a GPU reset the driver blames on the read-back
  // (GL_GUILTY_CONTEXT_RESET). Otherwise it is ours or the GPU's (another
  // reset, no framebuffer, a failed read): the frame is dropped.
  bool buffer_fault = false;
  // The GPU was reset meanwhile, not by this read-back as far as the driver
  // says: counted against the client (Limits::max_gpu_resets_in_a_row).
  bool reset = false;
  int width = 0, height = 0;
  std::vector<uint8_t> pixels;
};

struct GpuShared;  // what the worker thread may touch (oc_gpu.cc)

// EGL on GBM on one render node, and a worker thread with its own context.
// The worker touches only GpuShared and the Dmabufs it was given (each held
// by a shared_ptr), never the compositor, a client or a wl_resource.
class Gpu {
 public:
  // Null (and `*error` set) if the node can't be opened or has no usable EGL.
  // `external`: also offer pairs the driver samples only as external
  // textures (read-back samples that way; an embedder import may not).
  static std::unique_ptr<Gpu> Open(const std::string& node,
                                   bool external,
                                   std::string* error);
  // Stops the worker: waits for the read-back it is in (2 s at most; after
  // that it is left to finish alone, holding only GpuShared).
  ~Gpu();
  Gpu(const Gpu&) = delete;
  Gpu& operator=(const Gpu&) = delete;

  dev_t device() const { return device_; }
  const std::string& node() const { return node_; }
  const std::string& renderer() const { return renderer_; }
  // ARGB8888, XRGB8888, ABGR8888 and XBGR8888 with every modifier the
  // driver can sample (eglQueryDmaBufModifiersEXT; external-only ones as
  // Open was told).
  const std::vector<GpuFormat>& formats() const { return formats_; }
  const GpuFormat* Find(uint32_t format, uint64_t modifier) const;
  // The widest and tallest buffer the read-back context can draw (its
  // texture and viewport limits); larger buffers are refused when made.
  int max_size() const { return max_size_; }
  // The read-back context learns of GPU resets (and is then made again).
  bool sees_resets() const { return sees_resets_; }

  // Queues `buffer`, of client `client`, to be read back; its result comes
  // from TakeResults() once wake_fd() is readable. Returns the job's id
  // (never 0).
  uint64_t ReadBack(std::shared_ptr<const Dmabuf> buffer, int client);
  // Takes job `job`, or every job of `client`, out of the queue if not
  // started yet (no result comes for them); a started one goes on.
  void Cancel(uint64_t job);
  void CancelClient(int client);
  // Readable while results wait; TakeResults() drains it.
  int wake_fd() const;
  std::vector<ReadBackResult> TakeResults();

 private:
  Gpu() = default;
  std::shared_ptr<GpuShared> shared_;
  dev_t device_ = 0;
  std::string node_, renderer_;
  std::vector<GpuFormat> formats_;
  int max_size_ = 0;
  bool sees_resets_ = false;
  uint64_t next_job_ = 1;
};

}  // namespace oc
