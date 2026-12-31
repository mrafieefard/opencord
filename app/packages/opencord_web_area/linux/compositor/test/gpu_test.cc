// The compositor's GPU tests: zwp_linux_dmabuf_v1, frames the embedder
// imports, frames read back on the worker thread, and hostile dmabufs.
//
// Tests that need a render node (/dev/dri/renderD*) print "SKIP: <reason>"
// and pass where there is none (CI). The single-GPU tests use a Mesa node
// when there is one: the GPU client fills its buffers through gbm_bo_map.
#include <dlfcn.h>
#include <drm_fourcc.h>
#include <epoxy/egl.h>
#include <fcntl.h>
#include <link.h>
#include <gbm.h>
#include <sys/stat.h>
#include <sys/sysmacros.h>

#include "harness.h"
#include "oc_gpu.h"

namespace octest {
namespace {

bool Skip(const char* reason) {
  printf("SKIP: %s\n", reason);
  return true;
}

// The GBM backend of a render node: "drm" for Mesa, "nvidia"...; "" if it
// doesn't open.
std::string Backend(const std::string& node) {
  int fd = open(node.c_str(), O_RDWR | O_CLOEXEC);
  if (fd < 0)
    return "";
  std::string name;
  if (gbm_device* gbm = gbm_create_device(fd)) {
    name = gbm_device_get_backend_name(gbm);
    gbm_device_destroy(gbm);
  }
  close(fd);
  return name;
}

// A render node whose GBM is Mesa's, else the first one; "" if none.
std::string DrawingNode() {
  std::vector<std::string> nodes = oc::render_nodes();
  for (const std::string& n : nodes)
    if (Backend(n) == "drm")
      return n;
  return nodes.empty() ? "" : nodes[0];
}

oc::Options GpuOptions(const std::string& node, bool imports) {
  oc::Options options;
  options.gpu = true;
  options.render_node = node;
  options.embedder_imports = imports;
  return options;
}

// Sets one of the library's test switches (read when the GPU opens, and
// only in test builds: OC_COMPOSITOR_TESTING) while it lives.
class TestSwitch {
 public:
  TestSwitch(const char* name, const char* value) : name_(name) {
    setenv(name, value, 1);
  }
  ~TestSwitch() { unsetenv(name_); }
  TestSwitch(const TestSwitch&) = delete;
  TestSwitch& operator=(const TestSwitch&) = delete;

 private:
  const char* name_;
};

bool SameRgba(const uint8_t* got, int r, int g, int b, int a) {
  return got[0] == r && got[1] == g && got[2] == b && got[3] == a;
}

// The GPU client's page in `area` (64x32, or as `mode` says), on its own
// connection; `node` is the GPU it draws on ("" = the feedback's).
Proc* GpuPage(Harness& h,
              const char* mode,
              int64_t area,
              int w,
              int hgt,
              const std::string& node = "") {
  h.c->set_size(area, w, hgt, 1);
  std::vector<std::string> args = {mode, std::to_string(area)};
  if (!node.empty())
    args.push_back(node);
  return h.Spawn(OC_GPU_CLIENT, args, {area});
}

// ---------------------------------------------------------------------------

bool without_a_render_node_only_shared_memory_is_offered() {
  // Mutation: the dmabuf global is made whenever the render node opens,
  // `gpu` or not, so the client sees zwp_linux_dmabuf_v1 with gpu off.
  const std::string node = DrawingNode();
  struct Case {
    const char* what;
    bool gpu;
    std::string node;
  };
  const std::vector<Case> cases = {
      {"gpu off, with a render node", false,
       node.empty() ? "/dev/dri/renderD128" : node},
      {"gpu on, no render node", true, ""},
      {"gpu on, a render node that doesn't exist", true,
       "/nonexistent/renderD999"}};
  for (const Case& k : cases) {
    oc::Options options;
    options.gpu = k.gpu;
    options.render_node = k.node;
    Harness h(options);
    CHECK(h.c, "%s: no compositor", k.what);
    Proc* p = h.Spawn(OC_GPU_CLIENT, {"globals", "0"});
    CHECK(p && h.WaitSaw(p, {"GLOBALS"}), "%s: the client saw no globals",
          k.what);
    CHECK(Harness::Saw(p, {"GLOBAL wl_shm"}), "%s: no wl_shm", k.what);
    CHECK(!Harness::Saw(p, {"GLOBAL zwp_linux_dmabuf_v1"}),
          "%s: zwp_linux_dmabuf_v1 is offered", k.what);
    std::string why;
    CHECK(!h.c->gpu_buffers(&why), "%s: gpu_buffers() says yes", k.what);
    CHECK(!why.empty(), "%s: no reason given", k.what);
    printf("TEST %s: %s\n", k.what, why.c_str());
  }
  // And the control: with gpu on and a render node, it is offered.
  if (node.empty())
    return Skip("no render node, so the offered case wasn't checked");
  Harness h(GpuOptions(node, false));
  Proc* p = h.Spawn(OC_GPU_CLIENT, {"globals", "0"});
  CHECK(p && h.WaitSaw(p, {"GLOBALS"}), "the client saw no globals");
  CHECK(Harness::Saw(p, {"GLOBAL zwp_linux_dmabuf_v1"}),
        "gpu on with %s: zwp_linux_dmabuf_v1 isn't offered", node.c_str());
  return true;
}

bool the_render_node_is_found_from_an_egl_display() {
  // Mutation: render_node_of_egl_display returns "" whatever the display,
  // so no node is found.
  CHECK(oc::render_node_of_egl_display(nullptr).empty(),
        "a null display has a render node");
  std::vector<std::string> nodes = oc::render_nodes();
  if (nodes.empty())
    return Skip("no render node");
  for (const std::string& node : nodes) {
    int fd = open(node.c_str(), O_RDWR | O_CLOEXEC);
    CHECK(fd >= 0, "%s doesn't open", node.c_str());
    gbm_device* gbm = gbm_create_device(fd);
    CHECK(gbm, "%s: no GBM", node.c_str());
    EGLDisplay display =
        eglGetPlatformDisplayEXT(EGL_PLATFORM_GBM_KHR, gbm, nullptr);
    bool up = display != EGL_NO_DISPLAY &&
              eglInitialize(display, nullptr, nullptr);
    std::string found = up ? oc::render_node_of_egl_display(display) : "";
    printf("TEST %s (%s): found %s\n", node.c_str(),
           up ? eglQueryString(display, EGL_VENDOR) : "no EGL", found.c_str());
    if (up)
      eglTerminate(display);
    gbm_device_destroy(gbm);
    close(fd);
    CHECK(up, "%s: EGL doesn't start", node.c_str());
    CHECK(found == node, "%s: the display's node is \"%s\"", node.c_str(),
          found.c_str());
  }
  return true;
}

bool dmabuf_frames_arrive_on_the_render_node() {
  // Mutation: the feedback's main device is a render node other than the
  // one given (with two GPUs), so the client is told the wrong device.
  const std::string node = DrawingNode();
  if (node.empty())
    return Skip("no render node (/dev/dri/renderD*)");
  Harness h(GpuOptions(node, true));
  std::string why;
  CHECK(h.c->gpu_buffers(&why), "no GPU buffers on %s: %s", node.c_str(),
        why.c_str());
  // The feedback names the node given.
  struct stat st;
  CHECK(stat(node.c_str(), &st) == 0, "%s: no such node", node.c_str());
  char device[32];
  snprintf(device, sizeof(device), "MAIN_DEVICE %u:%u", major(st.st_rdev),
           minor(st.st_rdev));
  Proc* f = h.Spawn(OC_GPU_CLIENT, {"feedback", "0"});
  CHECK(f && h.WaitSaw(f, {"TRANCHES"}), "the client got no feedback");
  CHECK(Harness::Saw(f, {device}), "the feedback doesn't name %s (%s)",
        node.c_str(), device);
  CHECK(!Harness::Saw(f, {"TABLE 0"}), "the format table is empty");
  CHECK(Harness::Saw(f, {"LINEAR_ARGB 1"}), "linear ARGB8888 isn't offered");
  CHECK(Harness::Saw(f, {"TRANCHES 1"}), "not one tranche");

  // A GBM page: every commit is one dmabuf frame for the embedder, and the
  // buffer it shows is kept until the next frame is presented.
  Proc* p = GpuPage(h, "page", 60, 64, 32);
  CHECK(p && h.WaitSaw(p, {"COMMITTED 5"}), "the GBM page didn't commit");
  h.Pump(200);
  CHECK(h.frames[60] == 5, "%d frames for 5 commits", h.frames[60]);
  CHECK(h.dmabuf_frames[60] == 5, "%d dmabuf frames, not 5",
        h.dmabuf_frames[60]);
  const FrameSeen& seen = h.seen[60];
  CHECK(seen.dmabuf && !seen.has_pixels,
        "the frame isn't a dmabuf to import (dmabuf %d, pixels %d)",
        seen.dmabuf, seen.has_pixels);
  CHECK(seen.format == DRM_FORMAT_ARGB8888 &&
            seen.modifier == DRM_FORMAT_MOD_LINEAR && seen.width == 64 &&
            seen.height == 32,
        "the frame is %.4s 0x%llx %dx%d", (const char*)&seen.format,
        (unsigned long long)seen.modifier, seen.width, seen.height);
  CHECK(Harness::Saw(p, {"RELEASES 4"}),
        "the shown buffers weren't released one present later (4 of 5)");

  // The real client, drawing on the GPU, sends dmabufs.
  h.env["OC_TEST_GPU"] = "1";
  h.c->set_size(61, 400, 300, 1);
  Proc* web = h.SpawnPages({{"61", ""}});
  CHECK(web, "no WebKit client");
  CHECK(h.WaitFor([&] { return h.dmabuf_frames[61] >= 3; }, kStartMs),
        "the WebKit page sent %d dmabuf frames of %d", h.dmabuf_frames[61],
        h.frames[61]);
  printf("TEST WebKit dmabuf %.4s modifier 0x%llx %dx%d\n",
         (const char*)&h.seen[61].format,
         (unsigned long long)h.seen[61].modifier, h.seen[61].width,
         h.seen[61].height);
  return true;
}

bool a_dmabuf_frame_can_be_read_back_to_pixels() {
  // Mutation: the read-back result is delivered without its pixels
  // (has_pixels false), so the pixel checks fail.
  const std::string node = DrawingNode();
  if (node.empty())
    return Skip("no render node (/dev/dri/renderD*)");
  Harness h(GpuOptions(node, false));
  CHECK(h.c->gpu_buffers(nullptr), "no GPU buffers on %s", node.c_str());
  const struct {
    const char* mode;
    int64_t area;
  } pages[] = {{"page", 62}, {"page-tiled", 63}};
  for (auto& page : pages) {
    Proc* p = GpuPage(h, page.mode, page.area, 64, 32);
    CHECK(p && h.WaitSaw(p, {"COMMITTED 5"}), "%s didn't commit", page.mode);
    h.Pump(200);
    const FrameSeen& seen = h.seen[page.area];
    CHECK(h.frames[page.area] == 5, "%s: %d frames for 5 commits", page.mode,
          h.frames[page.area]);
    CHECK(seen.kind == "dmabuf" && seen.has_pixels && !seen.dmabuf,
          "%s: the frame is %s, pixels %d, dmabuf %d", page.mode,
          seen.kind.c_str(), seen.has_pixels, seen.dmabuf);
    CHECK(seen.width == 64 && seen.height == 32, "%s: %dx%d", page.mode,
          seen.width, seen.height);
    CHECK(SameRgba(seen.first, 30, 20, 10, 255) &&
              SameRgba(seen.last, 200, 20, 10, 255),
          "%s: top left %d,%d,%d,%d and bottom right %d,%d,%d,%d, not "
          "30,20,10,255 and 200,20,10,255",
          page.mode, seen.first[0], seen.first[1], seen.first[2],
          seen.first[3], seen.last[0], seen.last[1], seen.last[2],
          seen.last[3]);
    CHECK(Harness::Saw(p, {"RELEASES 5"}),
          "%s: a buffer read back wasn't released", page.mode);
  }

  // The real client's frames, read back: the page's background.
  h.env["OC_TEST_GPU"] = "1";
  h.c->set_size(64, 400, 300, 1);
  Proc* web = h.SpawnPages({{"64", ""}});
  CHECK(web, "no WebKit client");
  CHECK(h.WaitFor([&] { return h.dmabuf_frames[64] >= 3; }, kStartMs),
        "the WebKit page sent %d dmabuf frames of %d", h.dmabuf_frames[64],
        h.frames[64]);
  const FrameSeen& seen = h.seen[64];
  CHECK(seen.has_pixels && SameRgba(seen.last, 0xf4, 0xf1, 0xea, 255),
        "the WebKit page's corner is %d,%d,%d,%d, not its background",
        seen.last[0], seen.last[1], seen.last[2], seen.last[3]);

  // 3840x2160 frames: read back off the main thread.
  h.ResetStall();
  Proc* big = GpuPage(h, "page-big", 65, 3840, 2160);
  CHECK(big && h.WaitSaw(big, {"COMMITTED 3"}), "the big page didn't commit");
  h.Pump(200);
  CHECK(h.frames[65] == 3, "%d big frames for 3 commits", h.frames[65]);
  // Every column its own colour (B,G = x >> 8, x & 255): a texture
  // coordinate short of precision samples a neighbour somewhere across.
  const std::shared_ptr<oc::Frame> f = h.last_frame[65];
  CHECK(f && f->has_pixels && f->width == 3840 && f->height == 2160 &&
            f->pixels.size() == (size_t)3840 * 2160 * 4,
        "the big frame has no 3840x2160 pixels");
  for (int y : {0, 1079, 1080, 2159}) {
    const int red = y < 1080 ? 30 : 200;
    for (int x = 0; x < 3840; x++) {
      const uint8_t* px = f->pixels.data() + ((size_t)y * 3840 + x) * 4;
      CHECK(SameRgba(px, red, x & 255, x >> 8, 255),
            "the big frame's pixel %d,%d is %d,%d,%d,%d, not %d,%d,%d,255", x,
            y, px[0], px[1], px[2], px[3], red, x & 255, x >> 8);
    }
  }
  printf("TEST big frames: main loop blocked %lld ms at most\n",
         (long long)(h.max_gap_us / 1000));
  return true;
}

bool a_helper_on_another_gpu_than_the_hosts_still_draws() {
  // Mutation: pairs the host's driver samples only as external textures
  // aren't offered for read-back either; NVIDIA has linear ARGB8888 only so,
  // and the helper's linear buffer is refused (its client dropped).
  std::vector<std::string> nodes = oc::render_nodes();
  if (nodes.size() < 2)
    return Skip("one GPU (or none): no other GPU to draw the helper on");
  const std::string helper = DrawingNode();
  if (Backend(helper) != "drm")
    return Skip("no Mesa GPU to draw the helper's buffers with GBM");
  std::string host;
  for (const std::string& n : nodes)
    if (n != helper)
      host = n;
  printf("TEST host (the compositor's node) %s (%s), helper on %s (%s)\n",
         host.c_str(), Backend(host).c_str(), helper.c_str(),
         Backend(helper).c_str());
  Harness h(GpuOptions(host, false));
  std::string why;
  CHECK(h.c->gpu_buffers(&why), "no GPU buffers on %s: %s", host.c_str(),
        why.c_str());
  Proc* p = GpuPage(h, "page", 66, 64, 32, helper);
  CHECK(p && h.WaitSaw(p, {"COMMITTED 5"}), "the helper's page didn't commit");
  CHECK(Harness::Saw(p, {"GPU " + helper}), "the helper didn't draw on %s",
        helper.c_str());
  h.Pump(200);
  const FrameSeen& seen = h.seen[66];
  CHECK(h.frames[66] == 5, "%d frames for 5 commits", h.frames[66]);
  CHECK(seen.has_pixels && SameRgba(seen.first, 30, 20, 10, 255) &&
            SameRgba(seen.last, 200, 20, 10, 255),
        "the frame read back is %d,%d,%d,%d / %d,%d,%d,%d", seen.first[0],
        seen.first[1], seen.first[2], seen.first[3], seen.last[0],
        seen.last[1], seen.last[2], seen.last[3]);
  return true;
}

bool a_hostile_dmabuf_is_refused_and_the_compositor_goes_on() {
  // Mutation: zwp_linux_buffer_params.add doesn't check that the fd is a
  // dmabuf, so the not-dmabuf client isn't dropped.
  const std::string node = DrawingNode();
  if (node.empty())
    return Skip("no render node (/dev/dri/renderD*)");
  Harness h(GpuOptions(node, false));
  h.c->set_size(7, 400, 300, 1);
  Proc* good = h.SpawnPages({{"7", ""}});
  CHECK(good, "no client");
  CHECK(h.WaitFor([&] { return h.frames[7] >= 3; }, kStartMs),
        "the good client isn't drawing");
  auto goes_on = [&](const char* mode) {
    int before = h.frames[7];
    return h.WaitFor([&] { return h.frames[7] >= before + 5; }, 5000);
  };
  const char* dropped[] = {"bad-modifier", "huge",       "plane-gap",
                           "plane-index",  "plane-twice", "stride-lie",
                           "offset-lie",   "not-dmabuf", "fd-flood"};
  int64_t area = 70;
  for (const char* mode : dropped) {
    printf("TEST hostile dmabuf %s\n", mode);
    Proc* bad = GpuPage(h, mode, area++, 64, 32);
    CHECK(bad, "%s: no client", mode);
    CHECK(h.WaitFor([&] { return h.Gone(bad->client_id); }, 10000),
          "%s: the client wasn't dropped", mode);
    // Dropped by the compositor for a protocol error, not gone by itself.
    CHECK(h.WaitSaw(bad, {"DISCONNECTED error"}) &&
              !Harness::Saw(bad, {"DISCONNECTED error 0"}),
          "%s: the client left without a protocol error", mode);
    CHECK(goes_on(mode), "%s: the good client stopped drawing", mode);
  }
  // Legal, but the buffer or client goes while it is read back, or the
  // buffer can't be imported: no crash, the others go on.
  const struct {
    const char* mode;
    const char* line;
  } racy[] = {{"destroy-inflight", "DESTROYED"},
              {"surface-inflight", "DESTROYED"},
              {"exit-inflight", nullptr},
              {"import-fail", "COMMITTED"}};
  for (auto& r : racy) {
    printf("TEST racy dmabuf %s\n", r.mode);
    const int64_t a = area++;
    Proc* p = GpuPage(h, r.mode, a, r.line ? 64 : 3840, r.line ? 32 : 2160);
    CHECK(p, "%s: no client", r.mode);
    if (r.line)
      CHECK(h.WaitSaw(p, {r.line}) || Harness::Saw(p, {"NO TILED"}),
            "%s: the client didn't get there", r.mode);
    else
      CHECK(h.WaitFor([&] { return h.Gone(p->client_id); }, 10000),
            "%s: the client never went", r.mode);
    h.Pump(1000);
    printf("TEST %s: %d frames, client %s\n", r.mode, h.frames[a],
           h.Gone(p->client_id) ? "dropped" : "connected");
    // A buffer the driver won't import: its client is dropped, no frame.
    if (strcmp(r.mode, "import-fail") == 0 && !Harness::Saw(p, {"NO TILED"}))
      CHECK(h.Gone(p->client_id) && h.frames[a] == 0,
            "import-fail: the client wasn't dropped (%d frames)", h.frames[a]);
    CHECK(goes_on(r.mode), "%s: the good client stopped drawing", r.mode);
  }
  for (int g : h.gone)
    CHECK(g != good->client_id, "the good client was dropped");
  return true;
}

bool a_large_dmabuf_is_taken_only_as_large_as_its_page() {
  // Mutation: dmabufs are held to max_buffer_pixels (the large page's helper
  // is dropped), or to the ceiling alone (the small page's isn't).
  const std::string node = DrawingNode();
  if (node.empty())
    return Skip("no render node (/dev/dri/renderD*)");
  Harness h(GpuOptions(node, false));
  h.c->set_size(80, 3072, 1728, 2);
  Proc* p = h.Spawn(OC_GPU_CLIENT, {"page-6144x3456", "80"}, {80});
  CHECK(p && h.WaitSaw(p, {"COMMITTED 3"}),
        "the page sent no 6144x3456 GPU buffers");
  CHECK(h.WaitFor([&] { return h.frames[80] >= 1; }, kEventMs) &&
            h.seen[80].width == 6144 && h.seen[80].height == 3456 &&
            h.seen[80].has_pixels,
        "its frame wasn't read back");
  // Shrunk: a buffer for the size before is still taken.
  h.c->set_size(80, 400, 300, 1);
  h.Pump(100);
  CHECK(!h.Gone(p->client_id), "the page was dropped");
  // More than its page: refused for its dimensions (error 5).
  const struct {
    const char* mode;
    int w, h, scale;
  } refused[] = {{"claim-4100x4000", 400, 300, 1},
                 {"claim-6656x3840", 3072, 1728, 2},
                 // The ceiling, whatever the page was given.
                 {"claim-8192x4128", 16384, 16384, 8}};
  int64_t area = 81;
  for (auto& r : refused) {
    h.c->set_size(area, r.w, r.h, r.scale);
    Proc* bad = h.Spawn(OC_GPU_CLIENT, {r.mode, std::to_string(area)}, {area});
    area++;
    CHECK(bad && h.WaitSaw(bad, {"DISCONNECTED error"}), "%s: not dropped",
          r.mode);
    CHECK(Harness::Saw(bad, {"code 5 on zwp_linux_buffer_params_v1"}),
          "%s: dropped for something else than its size", r.mode);
  }
  return true;
}

bool a_compositor_destroyed_while_a_frame_is_read_back_goes_quietly() {
  // Mutation: FreeDmabuf leaves the read-back result source attached, so a
  // later main-loop iteration runs it on the freed compositor
  // (AddressSanitizer reports it).
  const std::string node = DrawingNode();
  if (node.empty())
    return Skip("no render node (/dev/dri/renderD*)");
  for (int round = 0; round < 3; round++) {
    Harness h(GpuOptions(node, false));
    Proc* p = GpuPage(h, "page-big", 75, 3840, 2160);
    CHECK(p, "no client");
    // The view is added when its first buffer is sent to be read back.
    CHECK(h.WaitFor([&] { return h.added_count[75] >= 1; }, kEventMs),
          "the big page wasn't shown");
    const int frames = h.frames[75];
    h.c.reset();
    printf("TEST round %d: compositor destroyed with %d frames read back\n",
           round, frames);
    h.Pump(300);  // nothing of it may run any more
  }
  return true;
}

bool copies_are_capped_across_all_clients() {
  // Mutation: the copy gate leaves out the compositor-wide budget, so two
  // flooding clients get hundreds of frames in the first second.
  oc::Limits limits;
  limits.max_total_copy_bytes_per_second = 64 * 64 * 4 * 3;  // 3 frames
  Harness h(limits);
  h.c->set_size(99, 64, 64, 1);
  h.c->set_size(97, 64, 64, 1);
  Proc* a = h.Spawn(OC_HOSTILE_CLIENT, {"flood", "99"}, {99});
  Proc* b = h.Spawn(OC_HOSTILE_CLIENT, {"flood", "97"}, {97});
  CHECK(a && b && h.WaitSaw(a, {"FLOODED"}) && h.WaitSaw(b, {"FLOODED"}),
        "the clients didn't flood");
  h.Pump(200);
  const int first = h.frames[99] + h.frames[97];
  // Two seconds at most have begun since the first copy.
  CHECK(first >= 1 && first <= 6,
        "%d frames of two clients at first, with 3 frames' bytes a second "
        "allowed in all",
        first);
  h.Pump(1500);
  CHECK(h.frames[99] >= 1 && h.frames[97] >= 1,
        "a client got no frame: %d and %d", h.frames[99], h.frames[97]);
  return true;
}


bool a_read_back_failure_that_isnt_the_clients_keeps_it_connected() {
  // Mutation: every failed read-back disconnects its client (the worker's
  // own failures too), so the client is dropped at its first commit.
  const std::string node = DrawingNode();
  if (node.empty())
    return Skip("no render node (/dev/dri/renderD*)");
  // "worker": the first read-back fails in the worker (no framebuffer, a
  // failed glReadPixels); "innocent"/"unknown": the GPU is reset in the
  // first one, not by it, and the worker carries on in a new context.
  for (const char* how : {"worker", "innocent", "unknown"}) {
    printf("TEST read-back failure: %s\n", how);
    TestSwitch fail("OC_TEST_READBACK_FAIL", how);
    Harness h(GpuOptions(node, false));
    CHECK(h.c->gpu_buffers(nullptr), "%s: no GPU buffers on %s", how,
          node.c_str());
    // Each commit once the one before is released: none is held, so 4 of
    // the 5 are frames.
    Proc* p = GpuPage(h, "page-serial", 62, 64, 32);
    CHECK(p, "%s: no client", how);
    CHECK(h.WaitSaw(p, {"COMMITTED 5"}), "%s: the page didn't commit 5 (%s)",
          how, h.Gone(p->client_id) ? "dropped" : "connected");
    h.Pump(200);
    CHECK(!h.Gone(p->client_id), "%s: the client was dropped", how);
    CHECK(h.frames[62] == 4, "%s: %d frames for 5 commits, the first failed",
          how, h.frames[62]);
    const FrameSeen& seen = h.seen[62];
    CHECK(seen.has_pixels && SameRgba(seen.first, 100, 20, 10, 255) &&
              SameRgba(seen.last, 100, 20, 10, 255),
          "%s: the last frame (commit 5) is %d,%d,%d,%d / %d,%d,%d,%d", how,
          seen.first[0], seen.first[1], seen.first[2], seen.first[3],
          seen.last[0], seen.last[1], seen.last[2], seen.last[3]);
    CHECK(Harness::Saw(p, {"RELEASES 5"}),
          "%s: the buffer whose read-back failed wasn't released", how);
  }
  return true;
}

bool a_buffer_larger_than_the_gpus_textures_is_refused_at_create() {
  // Mutation: the buffer's size isn't checked against the GPU's textures
  // when it is made, so it is accepted (and its read-back fails later).
  const std::string node = DrawingNode();
  if (node.empty())
    return Skip("no render node (/dev/dri/renderD*)");
  TestSwitch cap("OC_TEST_GPU_MAX_SIZE", "1024");  // as if the GPU's were
  for (bool imports : {false, true}) {
    const char* mode = imports ? "imported" : "read back";
    Harness h(GpuOptions(node, imports));
    CHECK(h.c->gpu_buffers(nullptr), "%s: no GPU buffers", mode);
    Proc* big = GpuPage(h, "page-big", 65, 3840, 2160);
    CHECK(big, "%s: no client", mode);
    CHECK(h.WaitFor([&] { return h.Gone(big->client_id); }, 10000),
          "%s: the 3840x2160 buffer's client wasn't dropped", mode);
    CHECK(h.WaitSaw(big, {"DISCONNECTED", "code 5 on zwp_linux_buffer_params"}),
          "%s: not refused with invalid_dimensions", mode);
    CHECK(h.frames[65] == 0, "%s: %d frames of it", mode, h.frames[65]);
    // Within the size, buffers are taken.
    Proc* p = GpuPage(h, "page", 62, 64, 32);
    CHECK(p && h.WaitSaw(p, {"COMMITTED 5"}), "%s: a 64x32 page didn't commit",
          mode);
    h.Pump(200);
    CHECK(h.frames[62] == 5, "%s: %d frames of the 64x32 page", mode,
          h.frames[62]);
  }
  return true;
}

bool a_commit_during_a_read_back_waits_for_the_late_present() {
  // Mutation: a present that comes while a read-back is in flight ends the
  // wait (ViewPresented's early return goes), so the next commit is read
  // back at once; the buffer read back before it is never released.
  const std::string node = DrawingNode();
  if (node.empty())
    return Skip("no render node (/dev/dri/renderD*)");
  TestSwitch slow("OC_TEST_READBACK_DELAY_MS", "250");
  Harness h(GpuOptions(node, false));
  h.auto_present = false;
  const int64_t a = 67;
  Proc* p = GpuPage(h, "page-count", a, 64, 32);
  CHECK(p, "no client");
  int presents = 0;
  bool over = false;  // more frames than presents + 1, at any time
  auto watch = [&] {
    if (h.frames[a] > presents + 1)
      over = true;
    return false;
  };
  const gint64 deadline = g_get_monotonic_time() + 30 * G_USEC_PER_SEC;
  while (g_get_monotonic_time() < deadline) {
    const bool got = h.WaitFor(
        [&] {
          watch();
          return h.frames[a] > presents;
        },
        1500);
    if (!got) {
      if (Harness::Saw(p, {"COMMITTED 12"}))
        break;  // done, and everything presented
      continue;
    }
    h.WaitFor(watch, 150);  // presented late; commits come meanwhile
    CHECK(!over && h.frames[a] == presents + 1, "%d frames for %d presents",
          h.frames[a], presents);
    h.c->view_presented(a, h.last_view[a]);
    presents++;
    // The embedder says it again while the next buffer is read back.
    h.WaitFor(watch, 30);
    h.c->view_presented(a, h.last_view[a]);
  }
  CHECK(Harness::Saw(p, {"COMMITTED 12"}), "the client didn't commit 12");
  CHECK(!over, "more frames than presents + 1");
  CHECK(h.frames[a] == presents, "%d frames for %d presents", h.frames[a],
        presents);
  CHECK(h.frames[a] < 12,
        "every commit became a frame: none waited for a present");
  const std::vector<int>& reds = h.pixel_history[a];
  CHECK((int)reds.size() == h.frames[a], "%zu frames with pixels of %d",
        reds.size(), h.frames[a]);
  std::string order;
  for (int red : reds)
    order += " " + std::to_string(red / 20);
  printf("TEST frames were commits%s, %d presents\n", order.c_str(), presents);
  for (size_t i = 1; i < reds.size(); i++)
    CHECK(reds[i] > reds[i - 1],
          "frame %zu is commit %d after commit %d: shown twice or out of "
          "order",
          i + 1, reds[i] / 20, reds[i - 1] / 20);
  CHECK(reds.back() == 240, "the last frame is commit %d, not the newest (12)",
        reds.back() / 20);
  CHECK(h.WaitSaw(p, {"RELEASED 12"}, 2000),
        "not every buffer was released (%s)",
        p->lines.empty() ? "" : p->lines.back().c_str());
  CHECK(!h.Gone(p->client_id), "the client was dropped");
  return true;
}

bool a_buffer_that_resets_the_gpu_drops_its_client() {
  // Mutation: a reset is never the buffer's fault (guilty or not), so the
  // client whose read-back reset the GPU stays connected.
  const std::string node = DrawingNode();
  if (node.empty())
    return Skip("no render node (/dev/dri/renderD*)");
  TestSwitch fail("OC_TEST_READBACK_FAIL", "guilty");
  Harness h(GpuOptions(node, false));
  Proc* p = GpuPage(h, "page", 62, 64, 32);
  CHECK(p, "no client");
  CHECK(h.WaitFor([&] { return h.Gone(p->client_id); }, 10000),
        "the client whose buffer reset the GPU wasn't dropped");
  CHECK(h.frames[62] == 0, "%d frames of it", h.frames[62]);
  // The worker goes on in a new context for the others.
  Proc* q = GpuPage(h, "page", 63, 64, 32);
  CHECK(q && h.WaitSaw(q, {"COMMITTED 5"}), "the next client didn't commit");
  h.Pump(200);
  CHECK(h.frames[63] == 5 && SameRgba(h.seen[63].last, 200, 20, 10, 255),
        "%d frames for the next client after the reset", h.frames[63]);
  return true;
}

bool a_client_whose_frames_keep_resetting_the_gpu_is_dropped() {
  // Mutation: resets that aren't the buffer's are never counted, so a
  // client whose read-backs reset the GPU again and again stays.
  const std::string node = DrawingNode();
  if (node.empty())
    return Skip("no render node (/dev/dri/renderD*)");
  const int limit = oc::Limits().max_gpu_resets_in_a_row;
  CHECK(limit == 3, "the limit is %d, the plans below are for 3", limit);
  const struct {
    const char* plan;  // OC_TEST_READBACK_FAIL: a word a read-back
    bool dropped;
    int frames;  // of 5 commits, each read back (none held)
  } cases[] = {
      {"innocent,unknown", false, 3},
      {"innocent,unknown,innocent", true, 0},
      // A read-back that works zeroes the count.
      {"innocent,innocent,ok,unknown,innocent", false, 1},
  };
  for (auto& k : cases) {
    printf("TEST resets: %s\n", k.plan);
    TestSwitch fail("OC_TEST_READBACK_FAIL", k.plan);
    Harness h(GpuOptions(node, false));
    Proc* p = GpuPage(h, "page-serial", 62, 64, 32);
    CHECK(p, "%s: no client", k.plan);
    if (k.dropped) {
      CHECK(h.WaitFor([&] { return h.Gone(p->client_id); }, 10000),
            "%s: the client wasn't dropped", k.plan);
    } else {
      CHECK(h.WaitSaw(p, {"COMMITTED 5"}), "%s: the page didn't commit 5",
            k.plan);
      h.Pump(200);
      CHECK(!h.Gone(p->client_id), "%s: the client was dropped", k.plan);
    }
    CHECK(h.frames[62] == k.frames, "%s: %d frames, not %d", k.plan,
          h.frames[62], k.frames);
  }
  return true;
}

bool an_innocent_reset_while_an_import_fails_keeps_the_client() {
  // Mutation: a failed import is the buffer's fault even when the GPU was
  // reset meanwhile (not by it), so the client is dropped.
  const std::string node = DrawingNode();
  if (node.empty())
    return Skip("no render node (/dev/dri/renderD*)");
  TestSwitch fail("OC_TEST_READBACK_FAIL", "innocent");
  Harness h(GpuOptions(node, false));
  Proc* p = GpuPage(h, "import-fail", 76, 64, 32);
  CHECK(p && h.WaitSaw(p, {"COMMITTED"}), "the client didn't commit");
  if (Harness::Saw(p, {"NO TILED"}))
    return Skip("no tiled modifier offered to make an import fail");
  h.Pump(1000);
  CHECK(!h.Gone(p->client_id),
        "the client was dropped for an import that failed in a reset");
  CHECK(h.frames[76] == 0, "%d frames", h.frames[76]);
  return true;
}

bool the_read_back_context_is_made_again_after_failing_to() {
  // Mutation: once making a new context after a reset fails, the worker
  // never tries again, so no client gets a GPU frame any more.
  const std::string node = DrawingNode();
  if (node.empty())
    return Skip("no render node (/dev/dri/renderD*)");
  TestSwitch fail("OC_TEST_READBACK_FAIL", "unknown");
  TestSwitch recreate("OC_TEST_RECREATE_FAIL", "2");  // the first 2 tries
  Harness h(GpuOptions(node, false));
  Proc* p = GpuPage(h, "page", 62, 64, 32);
  CHECK(p && h.WaitSaw(p, {"COMMITTED 5"}), "the first page didn't commit");
  h.Pump(200);
  CHECK(!h.Gone(p->client_id), "the first client was dropped");
  CHECK(h.frames[62] == 0, "%d frames without a context", h.frames[62]);
  // Tried again later (after 250 ms, then 500 ms more): pages draw again.
  h.Pump(1500);
  for (int64_t area = 63;; area++) {
    Proc* q = GpuPage(h, "page", area, 64, 32);
    CHECK(q && h.WaitSaw(q, {"COMMITTED 5"}), "page %lld didn't commit",
          (long long)area);
    h.Pump(200);
    if (h.frames[area] == 5)
      break;
    CHECK(area < 66, "still no frames 5 s after the reset");
    h.Pump(1000);
  }
  return true;
}

bool a_client_that_unmaps_before_its_result_still_answers_for_it() {
  // Mutation: ReadBacksDone looks for the surface first and skips a result
  // its surface forgot (unmapped meanwhile), so neither the blame nor the
  // reset count reaches the client.
  const std::string node = DrawingNode();
  if (node.empty())
    return Skip("no render node (/dev/dri/renderD*)");
  // Each result comes 150 ms after its job starts; the client unmaps at
  // once and maps again 250 ms later.
  TestSwitch slow("OC_TEST_READBACK_DELAY_MS", "150");
  const struct {
    const char* mode;
    const char* plan;
  } cases[] = {{"unmap-inflight", "guilty"},
               {"unmap-inflight", "innocent,unknown,innocent"},
               {"unmap-importfail", "ok"}};
  for (auto& k : cases) {
    printf("TEST unmapped before the result: %s, %s\n", k.mode, k.plan);
    TestSwitch fail("OC_TEST_READBACK_FAIL", k.plan);
    Harness h(GpuOptions(node, false));
    Proc* p = GpuPage(h, k.mode, 77, 64, 32);
    CHECK(p, "%s: no client", k.mode);
    CHECK(h.WaitFor(
              [&] {
                return h.Gone(p->client_id) ||
                       Harness::Saw(p, {"ROUNDS DONE"}) ||
                       Harness::Saw(p, {"NO TILED"});
              },
              10000),
          "%s, %s: the client didn't get anywhere", k.mode, k.plan);
    if (Harness::Saw(p, {"NO TILED"}))
      return Skip("no tiled modifier offered to make an import fail");
    CHECK(h.Gone(p->client_id), "%s, %s: the client wasn't dropped", k.mode,
          k.plan);
    CHECK(h.frames[77] == 0, "%s: %d frames", k.mode, h.frames[77]);
  }
  return true;
}

bool a_read_back_forgotten_before_it_starts_is_never_done() {
  // Mutation: Unmap leaves the forgotten read-back in the worker's queue,
  // so 20 commits unmapped at once keep the worker busy 20 x 200 ms, and
  // another page's first frame waits for all of them.
  const std::string node = DrawingNode();
  if (node.empty())
    return Skip("no render node (/dev/dri/renderD*)");
  TestSwitch slow("OC_TEST_READBACK_DELAY_MS", "200");
  Harness h(GpuOptions(node, false));
  Proc* burst = GpuPage(h, "unmap-burst", 78, 64, 32);
  CHECK(burst && h.WaitSaw(burst, {"BURST DONE"}), "the burst didn't end");
  const gint64 start = g_get_monotonic_time();
  Proc* p = GpuPage(h, "page", 79, 64, 32);
  CHECK(p, "no client");
  CHECK(h.WaitFor([&] { return h.frames[79] >= 1; }, 10000),
        "the page got no frame");
  const gint64 waited_ms = (g_get_monotonic_time() - start) / 1000;
  printf("TEST the page's first frame came %lld ms after the burst\n",
         (long long)waited_ms);
  CHECK(waited_ms < 1500,
        "the page's first frame waited %lld ms: the unmapped commits were "
        "read back",
        (long long)waited_ms);
  CHECK(!h.Gone(burst->client_id), "the burst's client was dropped");
  return true;
}

}  // namespace

bool an_embedder_that_stops_importing_gets_pixels() {
  // Mutation: stop_embedder_imports() does nothing → the frames after it
  // still come as dmabufs to import, without pixels.
  const std::string node = DrawingNode();
  if (node.empty())
    return Skip("no render node (/dev/dri/renderD*)");
  Harness h(GpuOptions(node, true));
  CHECK(h.c->gpu_buffers(nullptr), "no GPU buffers on %s", node.c_str());
  h.auto_present = false;
  Proc* p = GpuPage(h, "page", 66, 64, 32);
  CHECK(p && h.WaitFor([&] { return h.frames[66] >= 1; }, kStartMs),
        "the GBM page sent no frame");
  CHECK(h.seen[66].dmabuf && !h.seen[66].has_pixels,
        "the first frame isn't a dmabuf to import");
  // The embedder's import failed: it drops the frame, presents it, and
  // asks for pixels from now on.
  h.c->stop_embedder_imports();
  h.c->view_presented(66, h.last_view[66]);
  h.auto_present = true;
  CHECK(h.WaitSaw(p, {"COMMITTED 5"}), "the GBM page didn't commit");
  h.Pump(200);
  const FrameSeen& seen = h.seen[66];
  CHECK(h.frames[66] >= 2, "%d frames", h.frames[66]);
  CHECK(seen.kind == "dmabuf" && seen.has_pixels && !seen.dmabuf,
        "the last frame is %s, pixels %d, dmabuf %d", seen.kind.c_str(),
        seen.has_pixels, seen.dmabuf);
  CHECK(SameRgba(seen.first, 30, 20, 10, 255),
        "the frame read back starts %d,%d,%d,%d", seen.first[0], seen.first[1],
        seen.first[2], seen.first[3]);
  return true;
}

void KeepGpuDriversLoaded() {
  struct Open {
    int fd = -1;
    gbm_device* gbm = nullptr;
    EGLDisplay display = EGL_NO_DISPLAY;
  };
  std::vector<Open> opened;
  for (const std::string& node : oc::render_nodes()) {
    Open o;
    o.fd = open(node.c_str(), O_RDWR | O_CLOEXEC);
    o.gbm = o.fd >= 0 ? gbm_create_device(o.fd) : nullptr;
    if (o.gbm) {
      o.display = eglGetPlatformDisplayEXT(EGL_PLATFORM_GBM_KHR, o.gbm, nullptr);
      if (o.display != EGL_NO_DISPLAY &&
          !eglInitialize(o.display, nullptr, nullptr))
        o.display = EGL_NO_DISPLAY;
    }
    opened.push_back(o);
  }
  int pinned = 0;
  dl_iterate_phdr(
      [](dl_phdr_info* info, size_t, void* data) {
        if (info->dlpi_name && info->dlpi_name[0] &&
            dlopen(info->dlpi_name, RTLD_LAZY | RTLD_NOLOAD | RTLD_NODELETE))
          ++*static_cast<int*>(data);
        return 0;
      },
      &pinned);
  for (Open& o : opened) {
    if (o.display != EGL_NO_DISPLAY)
      eglTerminate(o.display);
    if (o.gbm)
      gbm_device_destroy(o.gbm);
    if (o.fd >= 0)
      close(o.fd);
  }
  printf("TEST %d libraries kept loaded (GPU drivers' leaks named)\n", pinned);
}

const std::vector<Test>& GpuTests() {
  static const std::vector<Test> tests = {
      TEST(without_a_render_node_only_shared_memory_is_offered),
      TEST(the_render_node_is_found_from_an_egl_display),
      TEST(dmabuf_frames_arrive_on_the_render_node),
      TEST(a_dmabuf_frame_can_be_read_back_to_pixels),
      TEST(a_helper_on_another_gpu_than_the_hosts_still_draws),
      TEST(a_hostile_dmabuf_is_refused_and_the_compositor_goes_on),
      TEST(a_large_dmabuf_is_taken_only_as_large_as_its_page),
      TEST(a_compositor_destroyed_while_a_frame_is_read_back_goes_quietly),
      TEST(copies_are_capped_across_all_clients),
      TEST(a_read_back_failure_that_isnt_the_clients_keeps_it_connected),
      TEST(a_buffer_larger_than_the_gpus_textures_is_refused_at_create),
      TEST(a_commit_during_a_read_back_waits_for_the_late_present),
      TEST(a_buffer_that_resets_the_gpu_drops_its_client),
      TEST(a_client_whose_frames_keep_resetting_the_gpu_is_dropped),
      TEST(an_innocent_reset_while_an_import_fails_keeps_the_client),
      TEST(the_read_back_context_is_made_again_after_failing_to),
      TEST(a_client_that_unmaps_before_its_result_still_answers_for_it),
      TEST(a_read_back_forgotten_before_it_starts_is_never_done),
      TEST(an_embedder_that_stops_importing_gets_pixels),
  };
  return tests;
}

}  // namespace octest
