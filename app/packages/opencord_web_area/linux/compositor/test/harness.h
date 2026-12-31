// The compositor tests' harness, shared by compositor_test.cc and
// gpu_test.cc: the trial's headless driver turned into a test harness. Each
// test makes its own oc::Compositor, starts clients on private connections
// and plays input as the plugin will.
#pragma once

#include <gio/gio.h>
#include <gio/gunixinputstream.h>
#include <glib-unix.h>
#include <linux/input-event-codes.h>
#include <unistd.h>

#include <algorithm>
#include <cstdio>
#include <cstring>
#include <functional>
#include <map>
#include <memory>
#include <string>
#include <vector>

#include "oc_compositor.h"

namespace octest {

constexpr int kStartMs = 60000;  // a WebKit page's first frames, cold
constexpr int kEventMs = 20000;

struct View {
  int64_t area = 0;
  bool popup = false;
  bool removed = false;
  bool placed = false;
  oc::ViewRect buffer, geometry;
};

struct Proc {
  GSubprocess* process = nullptr;
  int client_id = 0;
  std::string partial;  // stdout not yet ended by a newline
  std::vector<std::string> lines;
  guint watch = 0;
};

inline std::string g_failure;

// What a frame carried (the newest of its area).
struct FrameSeen {
  std::string kind;
  bool has_pixels = false;
  bool dmabuf = false;  // Frame::dmabuf set (for the embedder to import)
  int width = 0, height = 0;
  uint32_t format = 0;
  uint64_t modifier = 0;
  uint8_t first[4] = {0, 0, 0, 0};  // RGBA of the top left pixel
  uint8_t last[4] = {0, 0, 0, 0};   // and of the bottom right one
};

inline oc::Options OptionsWith(const oc::Limits& limits) {
  oc::Options options;
  options.limits = limits;
  return options;
}

class Harness {
 public:
  explicit Harness(const oc::Limits& limits = oc::Limits())
      : Harness(OptionsWith(limits)) {}
  explicit Harness(const oc::Options& options) {
    char tmpl[] = "/tmp/oc-compositor-test-XXXXXX";
    runtime_dir_ = mkdtemp(tmpl) ? tmpl : "";
    oc::Callbacks cb;
    cb.data = this;
    cb.view_added = [](void* d, int64_t area, uint32_t view, bool popup) {
      auto* h = static_cast<Harness*>(d);
      View& v = h->views[view];
      v.area = area;
      v.popup = popup;
      h->added_order.push_back(view);
      h->added_count[area]++;
      printf("TEST view %u added in area %lld (%s)\n", view, (long long)area,
             popup ? "popup" : "toplevel");
    };
    cb.view_moved = [](void* d, int64_t area, uint32_t view,
                       oc::ViewRect buffer, oc::ViewRect geometry) {
      View& v = static_cast<Harness*>(d)->views[view];
      v.placed = true;
      v.buffer = buffer;
      v.geometry = geometry;
    };
    cb.view_removed = [](void* d, int64_t area, uint32_t view) {
      auto* h = static_cast<Harness*>(d);
      h->views[view].removed = true;
      h->frames_at_removal[view] = h->frames_by_view[view];
      printf("TEST view %u removed\n", view);
    };
    cb.frame = [](void* d, std::shared_ptr<oc::Frame> f) {
      auto* h = static_cast<Harness*>(d);
      h->frames[f->area]++;
      h->frames_by_view[f->view]++;
      if (f->has_pixels && !f->pixels.empty()) {
        h->last_pixel[f->area] = f->pixels[0];
        h->pixel_history[f->area].push_back(f->pixels[0]);
      }
      h->last_frame[f->area] = f;
      FrameSeen& seen = h->seen[f->area];
      seen.kind = f->kind;
      seen.has_pixels = f->has_pixels;
      seen.dmabuf = f->dmabuf != nullptr;
      seen.width = f->width;
      seen.height = f->height;
      if (f->dmabuf) {
        seen.format = f->dmabuf->format;
        seen.modifier = f->dmabuf->modifier;
      }
      if (f->has_pixels &&
          f->pixels.size() >= (size_t)f->width * f->height * 4 &&
          !f->pixels.empty()) {
        memcpy(seen.first, f->pixels.data(), 4);
        memcpy(seen.last, f->pixels.data() + f->pixels.size() - 4, 4);
      }
      if (f->kind == "dmabuf")
        h->dmabuf_frames[f->area]++;
      if (!h->views[f->view].popup) {
        h->last_size[f->area] = {f->width, f->height};
        if (h->expected_size.count(f->area) &&
            h->expected_size[f->area] != std::make_pair(f->width, f->height))
          h->wrong_size[f->area]++;
      }
      h->last_view[f->area] = f->view;
      if (h->auto_present)
        h->c->view_presented(f->area, f->view);
    };
    cb.cursor = [](void* d, int64_t, const uint8_t*, int, int, int, int, int) {
      static_cast<Harness*>(d)->cursors++;
    };
    cb.client_gone = [](void* d, int id) {
      static_cast<Harness*>(d)->gone.push_back(id);
      printf("TEST client %d gone\n", id);
    };
    c = oc::Compositor::create(options, cb);
    // Wakes the loop so deadlines are seen, and measures how long the main
    // loop was blocked between two wake-ups.
    tick_ = g_timeout_add(
        10,
        [](gpointer d) -> gboolean {
          auto* h = static_cast<Harness*>(d);
          gint64 now = g_get_monotonic_time();
          if (h->last_tick_)
            h->max_gap_us = std::max(h->max_gap_us, now - h->last_tick_);
          h->last_tick_ = now;
          return TRUE;
        },
        this);
  }

  ~Harness() {
    for (auto& p : procs) {
      if (p->watch)
        g_source_remove(p->watch);
      g_subprocess_force_exit(p->process);
      g_subprocess_wait(p->process, nullptr, nullptr);
      g_object_unref(p->process);
    }
    c.reset();
    g_source_remove(tick_);
    if (!runtime_dir_.empty())
      g_rmdir(runtime_dir_.c_str());
  }

  // Starts `program args` on a new private connection, expected in `areas`.
  // Null on failure.
  Proc* Spawn(const char* program,
              const std::vector<std::string>& args,
              const std::vector<int64_t>& areas = {}) {
    int id = 0;
    int fd = c->add_client(&id);
    if (fd < 0)
      return nullptr;
    for (int64_t area : areas)
      c->expect_area(id, area);
    GSubprocessLauncher* launcher =
        g_subprocess_launcher_new(G_SUBPROCESS_FLAGS_STDOUT_PIPE);
    g_subprocess_launcher_take_fd(launcher, fd, 3);
    g_subprocess_launcher_setenv(launcher, "WAYLAND_SOCKET", "3", TRUE);
    // If WAYLAND_SOCKET were ignored, nothing else can be reached.
    g_subprocess_launcher_setenv(launcher, "WAYLAND_DISPLAY",
                                 "/nonexistent/oc-test-no-display", TRUE);
    g_subprocess_launcher_setenv(launcher, "XDG_RUNTIME_DIR",
                                 runtime_dir_.c_str(), TRUE);
    g_subprocess_launcher_setenv(launcher, "GDK_BACKEND", "wayland", TRUE);
    g_subprocess_launcher_unsetenv(launcher, "DISPLAY");
    g_subprocess_launcher_setenv(launcher, "NO_AT_BRIDGE", "1", TRUE);
    for (auto& [name, value] : env)
      g_subprocess_launcher_setenv(launcher, name.c_str(), value.c_str(), TRUE);
    // OC_TEST_WAYLAND_DEBUG=1 traces what the clients see.
    if (g_getenv("OC_TEST_WAYLAND_DEBUG"))
      g_subprocess_launcher_setenv(launcher, "WAYLAND_DEBUG", "1", TRUE);
    std::vector<const char*> argv = {program};
    for (auto& a : args)
      argv.push_back(a.c_str());
    argv.push_back(nullptr);
    GError* error = nullptr;
    GSubprocess* process =
        g_subprocess_launcher_spawnv(launcher, argv.data(), &error);
    g_object_unref(launcher);
    if (!process) {
      printf("TEST spawn %s: %s\n", program, error->message);
      g_error_free(error);
      return nullptr;
    }
    auto proc = std::make_unique<Proc>();
    proc->process = process;
    proc->client_id = id;
    int out = g_unix_input_stream_get_fd(
        G_UNIX_INPUT_STREAM(g_subprocess_get_stdout_pipe(process)));
    proc->watch = g_unix_fd_add(
        out, (GIOCondition)(G_IO_IN | G_IO_HUP | G_IO_ERR),
        [](int fd, GIOCondition, gpointer data) -> gboolean {
          auto* p = static_cast<Proc*>(data);
          char buf[4096];
          ssize_t n = read(fd, buf, sizeof(buf));
          if (n <= 0) {
            p->watch = 0;
            return G_SOURCE_REMOVE;
          }
          p->partial.append(buf, n);
          size_t nl;
          while ((nl = p->partial.find('\n')) != std::string::npos) {
            p->lines.push_back(p->partial.substr(0, nl));
            printf("  [client %d] %s\n", p->client_id,
                   p->lines.back().substr(0, 160).c_str());
            p->partial.erase(0, nl + 1);
          }
          return G_SOURCE_CONTINUE;
        },
        proc.get());
    procs.push_back(std::move(proc));
    return procs.back().get();
  }

  Proc* SpawnPages(const std::vector<std::pair<std::string, std::string>>&
                       pages) {  // area label, page hash
    std::vector<std::string> args;
    std::vector<int64_t> areas;
    for (auto& [label, hash] : pages) {
      args.push_back(label);
      args.push_back(std::string("file://") + OC_TEST_PAGE + hash);
      if (label != "none")
        areas.push_back(std::stoll(label));
    }
    return Spawn(OC_TEST_CLIENT, args, areas);
  }

  bool WaitFor(const std::function<bool()>& done, int timeout_ms) {
    gint64 deadline = g_get_monotonic_time() + (gint64)timeout_ms * 1000;
    while (!done()) {
      if (g_get_monotonic_time() > deadline)
        return false;
      g_main_context_iteration(nullptr, TRUE);
    }
    return true;
  }

  void Pump(int ms) {
    WaitFor([] { return false; }, ms);
  }

  // A hostile client in `mode`, its page in `area` (expected for it).
  Proc* Hostile(const char* mode, int64_t area) {
    return Spawn(OC_HOSTILE_CLIENT, {mode, std::to_string(area)}, {area});
  }

  bool WaitSaw(const Proc* proc,
               const std::vector<std::string>& parts,
               int timeout_ms = kEventMs) {
    return WaitFor([&] { return Saw(proc, parts); }, timeout_ms);
  }

  bool Gone(int client_id) {
    return std::find(gone.begin(), gone.end(), client_id) != gone.end();
  }

  void ResetStall() {
    max_gap_us = 0;
    last_tick_ = 0;
  }

  // A line of `proc` containing every one of `parts`.
  static bool Saw(const Proc* proc, const std::vector<std::string>& parts) {
    for (auto& line : proc->lines) {
      bool all = true;
      for (auto& part : parts)
        if (line.find(part) == std::string::npos)
          all = false;
      if (all)
        return true;
    }
    return false;
  }

  int Toplevels(int64_t area) {
    int n = 0;
    for (auto& [id, v] : views)
      if (v.area == area && !v.popup && !v.removed)
        n++;
    return n;
  }

  // The newest popup of `area` (live, or any), or 0.
  uint32_t Popup(int64_t area, bool live = true) {
    uint32_t found = 0;
    for (uint32_t id : added_order) {
      const View& v = views[id];
      if (v.area == area && v.popup && (!live || !v.removed))
        found = id;
    }
    return found;
  }

  void Click(int64_t area, double x, double y, uint32_t button = BTN_LEFT) {
    c->pointer_motion(area, x, y);
    Pump(30);
    c->pointer_button(area, button, true);
    Pump(30);
    c->pointer_button(area, button, false);
    Pump(60);
  }

  void Type(const std::string& text) {
    static const char* rows[] = {"1234567890-=", "qwertyuiop", "asdfghjkl",
                                 "zxcvbnm"};
    static const int base[] = {KEY_1, KEY_Q, KEY_A, KEY_Z};
    for (char ch : text) {
      bool shift = ch >= 'A' && ch <= 'Z';
      char lower = shift ? ch - 'A' + 'a' : ch;
      uint32_t key = 0;
      if (lower == ' ')
        key = KEY_SPACE;
      for (int r = 0; r < 4 && !key; r++)
        if (const char* p = strchr(rows[r], lower))
          key = base[r] + (p - rows[r]);
      if (!key)
        continue;
      if (shift)
        c->key(KEY_LEFTSHIFT, true);
      c->key(key, true);
      c->key(key, false);
      if (shift)
        c->key(KEY_LEFTSHIFT, false);
      Pump(15);
    }
  }

  std::unique_ptr<oc::Compositor> c;
  std::map<uint32_t, View> views;
  std::vector<uint32_t> added_order;
  std::map<int64_t, int> frames;
  std::map<int64_t, std::pair<int, int>> last_size, expected_size;
  std::map<int64_t, int> wrong_size;
  std::map<int64_t, uint32_t> last_view;
  std::map<int64_t, int> last_pixel;  // first byte of the newest frame
  std::map<int64_t, std::vector<int>> pixel_history;  // and of each frame
  std::map<int64_t, std::shared_ptr<oc::Frame>> last_frame;
  std::map<uint32_t, int> frames_by_view, frames_at_removal;
  std::map<int64_t, int> added_count;  // view_added, maps again included
  std::map<int64_t, FrameSeen> seen;
  std::map<int64_t, int> dmabuf_frames;
  // Set in the environment of clients spawned from then on.
  std::map<std::string, std::string> env;
  int cursors = 0;
  gint64 max_gap_us = 0, last_tick_ = 0;
  bool auto_present = true;  // present each frame as it arrives
  std::vector<int> gone;
  std::vector<std::unique_ptr<Proc>> procs;

 private:
  std::string runtime_dir_;
  guint tick_ = 0;
};

#define CHECK(cond, ...)                               \
  do {                                                 \
    if (!(cond)) {                                     \
      char text_[512];                                 \
      snprintf(text_, sizeof(text_), __VA_ARGS__);     \
      g_failure = std::string(text_) + " [" #cond "]"; \
      return false;                                    \
    }                                                  \
  } while (0)

inline bool Loaded(Harness& h, Proc* p, const char* area) {
  return h.WaitFor(
      [&] { return Harness::Saw(p, {std::string("PAGE ") + area, "loaded"}); },
      kStartMs);
}

inline bool Inside(const oc::ViewRect& r, int w, int h) {
  return r.width > 0 && r.height > 0 && r.x >= 0 && r.y >= 0 &&
         r.x + r.width <= w && r.y + r.height <= h;
}


struct Test {
  const char* name;
  bool (*run)();
};
#define TEST(name) {#name, name}

// gpu_test.cc
const std::vector<Test>& GpuTests();
// remote_test.cc
const std::vector<Test>& RemoteTests();
// Loads every render node's GBM and EGL drivers and keeps every library
// then loaded from being unloaded, so LeakSanitizer can name each frame of
// a driver's leak (an unloaded one is only "<unknown module>").
void KeepGpuDriversLoaded();

}  // namespace octest
