// The compositor's GPU tests: zwp_linux_dmabuf_v1, frames the embedder
// imports, frames read back on the worker thread, and hostile dmabufs.
//
// Tests that need a render node (/dev/dri/renderD*) print "SKIP: <reason>"
// and pass where there is none (CI). The single-GPU tests use a Mesa node
// when there is one: the GPU client fills its buffers through gbm_bo_map.
#include <drm_fourcc.h>
#include <epoxy/egl.h>
#include <fcntl.h>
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
  // Mutation: the feedback's main device is the first render node, not the
  // one given, so the client is told another device (with two GPUs); or
  // dmabuf buffers are refused, so no dmabuf frame arrives.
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
  CHECK(SameRgba(h.seen[65].last, 200, 20, 10, 255), "the big frame is wrong");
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

}  // namespace

const std::vector<Test>& GpuTests() {
  static const std::vector<Test> tests = {
      TEST(without_a_render_node_only_shared_memory_is_offered),
      TEST(the_render_node_is_found_from_an_egl_display),
      TEST(dmabuf_frames_arrive_on_the_render_node),
      TEST(a_dmabuf_frame_can_be_read_back_to_pixels),
      TEST(a_helper_on_another_gpu_than_the_hosts_still_draws),
      TEST(a_hostile_dmabuf_is_refused_and_the_compositor_goes_on),
      TEST(a_compositor_destroyed_while_a_frame_is_read_back_goes_quietly),
      TEST(copies_are_capped_across_all_clients),
  };
  return tests;
}

}  // namespace octest
