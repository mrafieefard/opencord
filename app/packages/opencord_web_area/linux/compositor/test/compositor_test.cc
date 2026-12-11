// The compositor's tests: the trial's headless driver turned into a test
// harness. Each test makes its own oc::Compositor, starts clients on private
// connections (the GTK/WebKitGTK test client, or the hostile client) and
// plays input as the plugin will.
//
// usage: oc_compositor_test [--list] [TEST...]   (all tests by default)
// Run by tests/compositor/run.sh inside `dbus-run-session`, with no
// WAYLAND_DISPLAY or DISPLAY: the clients reach only this compositor.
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

namespace {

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

std::string g_failure;

class Harness {
 public:
  explicit Harness(const oc::Limits& limits = oc::Limits()) {
    char tmpl[] = "/tmp/oc-compositor-test-XXXXXX";
    runtime_dir_ = mkdtemp(tmpl) ? tmpl : "";
    oc::Options options;
    options.limits = limits;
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
      if (f->has_pixels && !f->pixels.empty())
        h->last_pixel[f->area] = f->pixels[0];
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
  std::map<uint32_t, int> frames_by_view, frames_at_removal;
  std::map<int64_t, int> added_count;  // view_added, maps again included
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

bool Loaded(Harness& h, Proc* p, const char* area) {
  return h.WaitFor(
      [&] { return Harness::Saw(p, {std::string("PAGE ") + area, "loaded"}); },
      kStartMs);
}

bool Inside(const oc::ViewRect& r, int w, int h) {
  return r.width > 0 && r.height > 0 && r.x >= 0 && r.y >= 0 &&
         r.x + r.width <= w && r.y + r.height <= h;
}

// ---------------------------------------------------------------------------

bool a_toplevel_gets_its_size_and_delivers_frames() {
  // Mutation: the toplevel configure ignores set_size (sends 0×0), so GTK
  // draws its default 640×480 and the 400×300 check fails.
  Harness h;
  CHECK(h.c, "no compositor");
  h.c->set_size(7, 400, 300, 1);
  h.expected_size[7] = {400, 300};
  Proc* p = h.SpawnPages({{"7", ""}});
  CHECK(p, "no client");
  CHECK(h.WaitFor([&] { return h.frames[7] >= 5; }, kStartMs),
        "area 7 got %d frames", h.frames[7]);
  CHECK(h.Toplevels(7) == 1, "area 7 has %d toplevels", h.Toplevels(7));
  CHECK(h.last_size[7] == std::make_pair(400, 300), "frames are %dx%d",
        h.last_size[7].first, h.last_size[7].second);
  CHECK(h.wrong_size[7] == 0, "%d frames of area 7 weren't 400x300",
        h.wrong_size[7]);
  CHECK(Loaded(h, p, "7"), "the page didn't load");
  CHECK(Harness::Saw(p, {"PAGE 7", "\"w\":400", "\"h\":300"}),
        "the page doesn't see 400x300");
  return true;
}

bool two_toplevels_of_one_client_are_told_apart_by_area() {
  // Mutation: pointer events go to the first mapped toplevel whatever the
  // area, so the click in area 9 lands in area 7's page.
  Harness h;
  h.c->set_size(7, 400, 300, 1);
  h.c->set_size(9, 320, 200, 1);
  h.expected_size[7] = {400, 300};
  h.expected_size[9] = {320, 200};
  Proc* p = h.SpawnPages({{"7", ""}, {"9", ""}});
  CHECK(p, "no client");
  CHECK(
      h.WaitFor([&] { return h.frames[7] >= 3 && h.frames[9] >= 3; }, kStartMs),
      "frames: area 7 %d, area 9 %d", h.frames[7], h.frames[9]);
  CHECK(h.Toplevels(7) == 1 && h.Toplevels(9) == 1, "toplevels: %d and %d",
        h.Toplevels(7), h.Toplevels(9));
  CHECK(h.wrong_size[7] == 0 && h.wrong_size[9] == 0,
        "wrong sizes: area 7 %d, area 9 %d", h.wrong_size[7], h.wrong_size[9]);
  CHECK(Loaded(h, p, "7") && Loaded(h, p, "9"), "pages didn't load");
  h.Click(9, 31, 171);
  CHECK(h.WaitFor(
            [&] {
              return Harness::Saw(
                  p, {"PAGE 9", "pointerdown", "\"x\":31", "\"y\":171"});
            },
            kEventMs),
        "the click in area 9 didn't reach area 9's page");
  CHECK(!Harness::Saw(p, {"PAGE 7", "pointerdown"}),
        "the click in area 9 reached area 7's page");
  return true;
}

bool a_toplevel_without_an_area_is_closed_and_never_reported() {
  // Mutation: a toplevel with no area is accepted (bound to area 0 and
  // reported), so a second view is added and nothing is closed.
  Harness h;
  h.c->set_size(7, 400, 300, 1);
  Proc* a = h.SpawnPages({{"none", ""}, {"7", ""}});
  CHECK(a, "no client");
  CHECK(h.WaitFor([&] { return Harness::Saw(a, {"CLIENT closed none"}); },
                  kStartMs),
        "the toplevel without an area wasn't closed");
  CHECK(h.WaitFor([&] { return h.frames[7] >= 3; }, kStartMs),
        "area 7 got %d frames", h.frames[7]);
  // A second toplevel for an area that has one: closed too.
  Proc* b = h.SpawnPages({{"7", ""}});
  CHECK(b, "no second client");
  CHECK(
      h.WaitFor([&] { return Harness::Saw(b, {"CLIENT closed 7"}); }, kStartMs),
      "the second toplevel for area 7 wasn't closed");
  int before = h.frames[7];
  h.Pump(1000);
  CHECK(h.frames[7] > before, "area 7 stopped drawing");
  CHECK(h.added_order.size() == 1, "%zu views were reported, not 1",
        h.added_order.size());
  CHECK(h.views[h.added_order[0]].area == 7, "the view is in area %lld",
        (long long)h.views[h.added_order[0]].area);
  CHECK(!Harness::Saw(a, {"CLIENT closed 7"}), "area 7's page was closed");
  return true;
}

bool a_select_popup_stays_inside_the_area() {
  // Mutation: PlacePopup ignores the area (no flip, slide or clamp), so the
  // select near the bottom right opens below it, outside the area.
  Harness h;
  const int W = 400, H = 300;
  // The select (100×24) at each corner of a 400×300 area.
  const std::vector<std::pair<int, std::pair<int, int>>> cases = {
      {21, {10, 10}}, {22, {290, 10}}, {23, {10, 270}}, {24, {290, 270}}};
  std::vector<std::pair<std::string, std::string>> pages;
  for (auto& [area, pos] : cases) {
    h.c->set_size(area, W, H, 1);
    pages.push_back({std::to_string(area), "#sel=" + std::to_string(pos.first) +
                                               "," +
                                               std::to_string(pos.second)});
  }
  Proc* p = h.SpawnPages(pages);
  CHECK(p, "no client");
  for (auto& [area, pos] : cases) {
    CHECK(Loaded(h, p, std::to_string(area).c_str()), "area %d didn't load",
          area);
    CHECK(h.WaitFor([&, a = area] { return h.frames[a] >= 2; }, kStartMs),
          "area %d isn't drawing", area);
    h.Click(area, pos.first + 50, pos.second + 12);
    CHECK(h.WaitFor(
              [&, a = area] {
                uint32_t v = h.Popup(a);
                return v && h.views[v].placed;
              },
              kEventMs),
          "the select in area %d opened no popup", area);
    const View& v = h.views[h.Popup(area)];
    printf("TEST area %d: select at %d,%d, popup geometry %d,%d %dx%d\n", area,
           pos.first, pos.second, v.geometry.x, v.geometry.y, v.geometry.width,
           v.geometry.height);
    CHECK(Inside(v.geometry, W, H),
          "area %d: popup %d,%d %dx%d leaves [0,%d]x[0,%d]", area, v.geometry.x,
          v.geometry.y, v.geometry.width, v.geometry.height, W, H);
    uint32_t popup = h.Popup(area);
    h.c->dismiss_popups(area);
    CHECK(h.WaitFor([&] { return h.views[popup].removed; }, kEventMs),
          "area %d: the popup stayed after dismiss", area);
  }
  // The same select again: GTK makes the popup again, and it is placed and
  // dismissed like the first.
  h.Click(21, 60, 22);
  CHECK(h.WaitFor(
            [&] {
              uint32_t v = h.Popup(21);
              return v && h.views[v].placed;
            },
            kEventMs),
        "the select in area 21 didn't open a second time");
  uint32_t again = h.Popup(21);
  CHECK(Inside(h.views[again].geometry, W, H),
        "the second popup leaves the area");
  h.c->dismiss_popups(21);
  CHECK(h.WaitFor([&] { return h.views[again].removed; }, kEventMs),
        "the second popup stayed after dismiss");
  return true;
}

bool the_wheel_scrolls_and_the_right_button_opens_the_context_menu() {
  // Mutation: pointer_axis sends no wl_pointer.axis, so the scroller never
  // scrolls.
  Harness h;
  h.c->set_size(7, 400, 300, 1);
  Proc* p = h.SpawnPages({{"7", ""}});
  CHECK(p && Loaded(h, p, "7"), "the page didn't load");
  CHECK(h.WaitFor([&] { return h.frames[7] >= 2; }, kStartMs), "no frames");
  h.c->pointer_motion(7, 100, 170);
  h.Pump(100);
  for (int i = 0; i < 3; i++) {
    h.c->pointer_axis(7, 0, 15);
    h.Pump(100);
  }
  CHECK(
      h.WaitFor([&] { return Harness::Saw(p, {"PAGE 7", "\"t\":\"scroll\""}); },
                kEventMs),
      "the wheel didn't scroll the list");
  CHECK(Harness::Saw(p, {"PAGE 7", "\"t\":\"wheel\"", "\"dy\":"}),
        "no wheel event");
  h.Click(7, 300, 200, BTN_RIGHT);
  CHECK(h.WaitFor(
            [&] {
              return Harness::Saw(p, {"PAGE 7", "contextmenu", "\"x\":300"});
            },
            kEventMs),
        "the right button didn't fire contextmenu");
  CHECK(h.WaitFor([&] { return h.Popup(7) != 0; }, kEventMs),
        "no context menu popup");
  uint32_t menu = h.Popup(7);
  h.c->dismiss_popups(7);
  CHECK(h.WaitFor([&] { return h.views[menu].removed; }, kEventMs),
        "the context menu stayed after dismiss");
  // Dismissed, the menu leaves no grab behind: the page takes clicks again.
  h.Click(7, 333, 44);
  CHECK(h.WaitFor(
            [&] {
              return Harness::Saw(p, {"PAGE 7", "pointerdown", "\"x\":333"});
            },
            kEventMs),
        "the page lost clicks after the menu was dismissed");
  return true;
}

bool typing_reaches_the_focused_field() {
  // Mutation: keyboard_focus(area, false) is ignored, so the "z" typed after
  // it reaches area 9's field.
  Harness h;
  h.c->set_size(7, 400, 300, 1);
  h.c->set_size(9, 400, 300, 1);
  Proc* a = h.SpawnPages({{"7", ""}});
  Proc* b = h.SpawnPages({{"9", ""}});
  CHECK(a && b, "no clients");
  CHECK(Loaded(h, a, "7") && Loaded(h, b, "9"), "pages didn't load");
  h.c->keyboard_focus(7, true);
  h.Click(7, 120, 71);  // the text field
  h.Type("Hello oc");
  CHECK(
      h.WaitFor(
          [&] { return Harness::Saw(a, {"PAGE 7", "\"value\":\"Hello oc\""}); },
          kEventMs),
      "the text didn't reach area 7's field");
  CHECK(!Harness::Saw(b, {"\"t\":\"input\""}), "area 9's field got keys");
  // Focus moves to the other client.
  h.Click(9, 120, 71);
  h.c->keyboard_focus(9, true);
  h.Type("ok");
  CHECK(
      h.WaitFor([&] { return Harness::Saw(b, {"PAGE 9", "\"value\":\"ok\""}); },
                kEventMs),
      "the text didn't reach area 9's field");
  CHECK(!Harness::Saw(a, {"\"value\":\"Hello oco"}),
        "area 7 kept the keyboard");
  // Unfocused: keys go nowhere.
  h.c->keyboard_focus(9, false);
  h.Type("z");
  h.Pump(800);
  CHECK(!Harness::Saw(b, {"\"value\":\"okz\""}),
        "keys reached an unfocused page");
  CHECK(!Harness::Saw(a, {"z\""}), "keys reached area 7");
  return true;
}

bool a_client_that_sends_garbage_is_dropped_and_the_compositor_goes_on() {
  // Mutation: shm create_buffer skips the max_buffer_pixels check, so the
  // big-buffer client is never dropped.
  Harness h;
  h.c->set_size(7, 400, 300, 1);
  Proc* good = h.SpawnPages({{"7", ""}});
  CHECK(good, "no client");
  CHECK(h.WaitFor([&] { return h.frames[7] >= 3; }, kStartMs),
        "the good client isn't drawing");
  const char* modes[] = {"surfaces",
                         "popups",
                         "big-buffer",
                         "big-pool",
                         "destroyed-object",
                         "bad-version",
                         "destroy-mid-commit",
                         "close-mid-request",
                         "garbage",
                         "object-flood",
                         "big-side",
                         "pools",
                         "pool-fds",
                         "buffers",
                         "pointers",
                         "keyboards",
                         "data-devices"};
  for (const char* mode : modes) {
    printf("TEST hostile mode %s\n", mode);
    Proc* bad = h.Spawn(OC_HOSTILE_CLIENT, {mode});
    CHECK(bad, "%s: no hostile client", mode);
    int id = bad->client_id;
    CHECK(h.WaitFor(
              [&] {
                for (int g : h.gone)
                  if (g == id)
                    return true;
                return false;
              },
              10000),
          "%s: the hostile client wasn't dropped", mode);
    int before = h.frames[7];
    CHECK(h.WaitFor([&] { return h.frames[7] >= before + 5; }, 5000),
          "%s: the good client stopped drawing (%d frames)", mode,
          h.frames[7] - before);
  }
  for (int g : h.gone)
    CHECK(g != good->client_id, "the good client was dropped");
  CHECK(h.Toplevels(7) == 1, "area 7 lost its page");
  for (auto& [id, v] : h.views)
    CHECK(v.area == 7, "a hostile client's view was reported (area %lld)",
          (long long)v.area);
  return true;
}

bool a_client_that_commits_without_waiting_is_paced_by_the_embedder() {
  // Mutation: a commit is copied and delivered even while the view's last
  // frame isn't presented, so all 300 frames arrive.
  Harness h;
  h.auto_present = false;
  h.c->set_size(99, 64, 64, 1);
  Proc* flood = h.Spawn(OC_HOSTILE_CLIENT, {"flood"}, {99});
  CHECK(flood, "no client");
  CHECK(h.WaitFor([&] { return Harness::Saw(flood, {"FLOODED"}); }, kEventMs),
        "the client didn't flood");
  h.Pump(300);
  CHECK(h.frames[99] == 1, "%d frames before any was presented, not 1",
        h.frames[99]);
  for (int i = 0; i < 5; i++) {
    h.c->view_presented(99, h.last_view[99]);
    h.Pump(50);
  }
  // One frame per present: the newest buffer was kept, the others released.
  CHECK(h.frames[99] >= 2 && h.frames[99] <= 6, "%d frames for 5 presents",
        h.frames[99]);
  return true;
}

bool a_held_buffer_never_replaces_a_newer_frame() {
  // Mutation: Hold keeps the buffer it already holds and releases the new
  // one, so the present brings B (80), not C (120).
  // (Round 2: nothing is copied before a present, so A alone arrives first;
  // B is replaced by C while held, and the present brings C, by its pixels.
  // The first round's mutation, the direct copy keeping the held buffer,
  // can't happen in this order any more.)
  Harness h;
  h.auto_present = false;
  h.c->set_size(98, 64, 64, 1);
  Proc* p = h.Spawn(OC_HOSTILE_CLIENT, {"stale"}, {98});
  CHECK(p, "no client");
  CHECK(h.WaitFor([&] { return Harness::Saw(p, {"COMMITTED"}); }, kEventMs),
        "the client didn't commit A, B and C");
  h.Pump(200);
  CHECK(h.frames[98] == 1, "%d frames before A was presented, not 1 (A)",
        h.frames[98]);
  CHECK(h.last_pixel[98] == 40, "the first frame is %d, not A (40)",
        h.last_pixel[98]);
  h.c->view_presented(98, h.last_view[98]);
  h.Pump(200);
  CHECK(h.frames[98] == 2, "%d frames after A was presented, not 2 (A, C)",
        h.frames[98]);
  CHECK(h.last_pixel[98] == 120, "the frame after A is %d, not C (120)",
        h.last_pixel[98]);
  h.c->view_presented(98, h.last_view[98]);
  h.Pump(200);
  CHECK(h.frames[98] == 2, "%d frames after C was presented: B came after C",
        h.frames[98]);
  return true;
}

bool more_clients_than_the_limit_are_refused() {
  // Mutation: add_client ignores max_clients, so the fourth is accepted.
  oc::Limits limits;
  limits.max_clients = 3;
  Harness h(limits);
  std::vector<int> fds, ids;
  for (int i = 0; i < 3; i++) {
    int id = 0;
    int fd = h.c->add_client(&id);
    CHECK(fd >= 0, "client %d refused", i);
    fds.push_back(fd);
    ids.push_back(id);
  }
  int id = 0;
  int extra = h.c->add_client(&id);
  if (extra >= 0)
    close(extra);
  CHECK(extra < 0, "a fourth client was accepted");
  h.c->remove_client(ids[0]);
  int again = h.c->add_client(&id);
  CHECK(again >= 0, "no room after remove_client");
  close(again);
  for (int fd : fds)
    close(fd);
  // Hang-ups: fds[1], fds[2] and `again`; ids[0] was removed by the host.
  CHECK(h.WaitFor([&] { return h.gone.size() >= 3; }, 2000),
        "client_gone %zu times for 3 hang-ups", h.gone.size());
  h.Pump(100);
  CHECK(h.gone.size() == 3, "client_gone %zu times for 3 hang-ups",
        h.gone.size());
  for (int g : h.gone)
    CHECK(g != ids[0], "client_gone for a removed client");
  return true;
}

// A page in area 7 with the keyboard and the host clipboard set.
void FocusedArea(Harness& h) {
  h.c->set_size(7, 400, 300, 1);
  h.c->set_host_selection("oc-clip");
  h.c->keyboard_focus(7, true);
}

bool a_client_that_exits_while_its_popup_has_the_keyboard_leaves_the_app_up() {
  // Mutation: Alive() is true for a client being destroyed and
  // SendSelectionOffer drops its `!cs->client` check, so the popup's
  // destruction moves focus to its page and the clipboard offer is made for
  // a null wl_client (SEGV). (Each alone is caught by the other.)
  Harness h;
  FocusedArea(h);
  // The client exits with its popup, page and data device alive.
  Proc* a = h.Hostile("grab-exit", 7);
  CHECK(a, "no client");
  CHECK(h.WaitFor([&] { return h.Gone(a->client_id); }, kEventMs),
        "the client that exited wasn't reported gone");
  CHECK(h.Toplevels(7) == 0 && h.Popup(7) == 0,
        "the gone client's views are still reported");
  Proc* d = h.Hostile("claim", 7);
  CHECK(d && h.WaitSaw(d, {"SHOWN"}), "a new page in area 7 wasn't shown");
  return true;
}

bool a_client_removed_while_its_popup_has_the_keyboard_leaves_the_app_up() {
  // Mutation: as above (Alive() true, no `!cs->client` check);
  // remove_client's wl_client_destroy takes the same path (SEGV).
  Harness h;
  FocusedArea(h);
  Proc* b = h.Hostile("grab-wait", 7);
  CHECK(b, "no second client");
  CHECK(h.WaitSaw(b, {"READY"}), "the second client didn't get ready");
  CHECK(h.WaitFor([&] { return h.Toplevels(7) == 1 && h.Popup(7) != 0; },
                  kEventMs),
        "the second client's page and popup weren't shown");
  h.Pump(300);
  h.c->remove_client(b->client_id);
  CHECK(h.WaitFor([&] { return h.Toplevels(7) == 0 && h.Popup(7) == 0; },
                  kEventMs),
        "the removed client's views are still reported");
  // And the compositor goes on.
  Proc* d = h.Hostile("claim", 7);
  CHECK(d && h.WaitSaw(d, {"SHOWN"}), "a new page in area 7 wasn't shown");
  return true;
}

bool a_page_is_shown_only_in_an_area_expected_for_its_client() {
  // Mutation: TlSetAppId ignores the expected areas, so the squatter's page
  // in area 5 is shown.
  Harness h;
  h.c->set_size(5, 200, 200, 1);
  h.c->set_size(6, 200, 200, 1);
  // Area 5 belongs to a client that hasn't made its page yet.
  int owner = 0;
  int owner_fd = h.c->add_client(&owner);
  CHECK(owner_fd >= 0, "no owner client");
  h.c->expect_area(owner, 5);
  Proc* squat = h.Spawn(OC_HOSTILE_CLIENT, {"claim", "5"}, {});
  Proc* other = h.Spawn(OC_HOSTILE_CLIENT, {"claim", "5"}, {6});
  Proc* unsized = h.Hostile("claim", 8);  // expected, never sized
  Proc* good = h.Hostile("claim", 6);
  CHECK(squat && other && unsized && good, "no clients");
  for (Proc* p : {squat, other, unsized, good})
    CHECK(h.WaitFor(
              [&] {
                return Harness::Saw(p, {"CLOSED"}) ||
                       Harness::Saw(p, {"SHOWN"});
              },
              kEventMs),
          "client %d didn't finish its claim", p->client_id);
  close(owner_fd);
  CHECK(Harness::Saw(squat, {"CLOSED"}),
        "a client expected nowhere took area 5");
  CHECK(Harness::Saw(other, {"CLOSED"}),
        "a client expected in area 6 took area 5");
  CHECK(Harness::Saw(unsized, {"CLOSED"}),
        "a page was shown in area 8, which was never sized");
  CHECK(Harness::Saw(good, {"SHOWN"}), "the expected page wasn't shown");
  for (auto& [id, v] : h.views)
    CHECK(v.area == 6, "a view was reported in area %lld", (long long)v.area);
  CHECK(h.Toplevels(6) == 1, "area 6 has %d pages", h.Toplevels(6));
  return true;
}

bool copies_cost_pixels_not_stride() {
  // Mutation: ReadShmPixels reads stride * (height - 1) + width * 4 bytes, so
  // each copy of the 64x64 buffer with a 2 MiB stride reads 126 MiB and the
  // main loop stalls for seconds.
  Harness h;
  h.c->set_size(97, 64, 64, 1);
  Proc* p = h.Hostile("big-stride", 97);
  CHECK(p, "no client");
  h.ResetStall();
  bool flooded = h.WaitSaw(p, {"FLOODED"});
  h.Pump(500);
  CHECK(flooded, "the client didn't finish its commits");
  CHECK(h.frames[97] >= 1, "no frame");
  CHECK(h.max_gap_us < 1000000, "the main loop was blocked for %lld ms",
        (long long)(h.max_gap_us / 1000));
  return true;
}

bool a_view_never_presented_is_copied_once() {
  // Mutation: the 100 ms frame-callback timeout also ends the wait for a
  // present, so a client that waits for each callback is copied 10 times a
  // second with nothing presented.
  Harness h;
  h.auto_present = false;
  h.c->set_size(96, 64, 64, 1);
  Proc* p = h.Hostile("callback-flood", 96);
  CHECK(p, "no client");
  CHECK(h.WaitSaw(p, {"DONE"}), "the client's frame callbacks stalled");
  h.Pump(300);
  CHECK(h.frames[96] == 1, "%d frames with none presented, not 1",
        h.frames[96]);
  h.c->view_presented(96, h.last_view[96]);
  h.Pump(300);
  CHECK(h.frames[96] == 2, "%d frames after the present, not 2", h.frames[96]);
  CHECK(h.last_pixel[96] == 1, "the present brought %d, not the newest (1)",
        h.last_pixel[96]);
  return true;
}

bool copies_are_capped_per_view_and_per_client() {
  // Mutation: the copy gate always allows, so with presents at once every
  // one of the 300 commits is copied.
  {
    oc::Limits limits;
    limits.max_copies_per_second = 5;
    Harness h(limits);
    h.c->set_size(99, 64, 64, 1);
    Proc* p = h.Spawn(OC_HOSTILE_CLIENT, {"flood"}, {99});
    CHECK(p && h.WaitSaw(p, {"FLOODED"}), "the client didn't flood");
    h.Pump(200);
    int first = h.frames[99];
    CHECK(first >= 1 && first <= 5,
          "%d frames in the first second, with 5 copies a second allowed",
          first);
    h.Pump(1500);  // the held, newest buffer comes in the next second
    CHECK(h.frames[99] > first && h.frames[99] <= first + 5,
          "%d frames after the first second, from %d", h.frames[99], first);
  }
  {
    oc::Limits limits;
    limits.max_copy_bytes_per_second = 64 * 64 * 4 * 3;  // 3 frames
    Harness h(limits);
    h.c->set_size(99, 64, 64, 1);
    Proc* p = h.Spawn(OC_HOSTILE_CLIENT, {"flood"}, {99});
    CHECK(p && h.WaitSaw(p, {"FLOODED"}), "the client didn't flood");
    h.Pump(200);
    int first = h.frames[99];
    CHECK(first >= 1 && first <= 3,
          "%d frames in the first second, with 3 frames' bytes allowed", first);
    h.Pump(1500);
    CHECK(h.frames[99] > first && h.frames[99] <= first + 3,
          "%d frames after the first second, from %d", h.frames[99], first);
  }
  return true;
}

bool a_view_mapped_again_and_again_is_paced() {
  // Mutation: a map is never held, so each of the 60 unmaps and maps is
  // reported (view_added 61 times).
  Harness h;  // max_maps_per_second 10
  h.c->set_size(95, 64, 64, 1);
  Proc* p = h.Hostile("remap", 95);
  CHECK(p, "no client");
  gint64 start = g_get_monotonic_time();
  CHECK(h.WaitSaw(p, {"REMAPPED"}), "the client didn't finish");
  h.Pump(100);
  int seconds = (int)((g_get_monotonic_time() - start) / 1000000) + 1;
  CHECK(h.added_count[95] <= 10 * seconds,
        "%d maps in %d s, with 10 a second allowed", h.added_count[95],
        seconds);
  return true;
}

bool cursor_copies_are_paced() {
  // Mutation: every cursor commit is copied at once, so 300 cursor images
  // reach the embedder.
  oc::Limits limits;
  limits.max_copies_per_second = 5;
  Harness h(limits);
  h.c->set_size(94, 200, 200, 1);
  Proc* p = h.Hostile("cursor-flood", 94);
  CHECK(p && h.WaitSaw(p, {"MAPPED"}), "the page wasn't shown");
  h.Pump(100);
  h.c->pointer_motion(94, 50, 50);
  CHECK(h.WaitSaw(p, {"FLOODED"}), "the client didn't flood its cursor");
  h.Pump(200);
  int first = h.cursors;
  CHECK(first >= 1 && first <= 5,
        "%d cursor images in the first second, with 5 allowed", first);
  h.Pump(1500);  // the newest, held, comes in the next second
  CHECK(h.cursors > first && h.cursors <= first + 5,
        "%d cursor images after the first second, from %d", h.cursors, first);
  return true;
}

bool the_clipboard_goes_only_to_the_focused_page_and_only_into_a_pipe() {
  // Mutation: OfferReceive writes to any fd, from any offer, focused or not:
  // the regular file and the old offer both get the text.
  Harness h;
  h.c->set_size(93, 64, 64, 1);
  h.c->set_host_selection("oc-clip-text");
  Proc* p = h.Hostile("clipboard", 93);
  CHECK(p && h.WaitSaw(p, {"MAPPED"}), "the page wasn't shown");
  h.c->keyboard_focus(93, true);
  CHECK(h.WaitSaw(p, {"FILE"}), "the client didn't paste");
  h.c->keyboard_focus(93, false);
  CHECK(h.WaitSaw(p, {"STALE"}), "the client didn't try the old offer");
  CHECK(Harness::Saw(p, {"PIPE oc-clip-text"}),
        "the focused page didn't get the clipboard");
  CHECK(Harness::Saw(p, {"FILE 0"}), "the clipboard was written to a file");
  CHECK(Harness::Saw(p, {"STALE 0"}),
        "the old offer still worked after the keyboard left");
  return true;
}

bool a_dismiss_in_an_unfocused_area_gives_no_keys_or_clipboard() {
  // Mutation: DismissPopups gives the popup full keyboard focus, so the page
  // gets the key the user holds and a clipboard offer.
  Harness h;
  h.c->set_size(92, 200, 200, 1);
  h.c->set_size(91, 200, 200, 1);
  h.c->set_host_selection("secret");
  h.c->keyboard_focus(91, true);  // the user is elsewhere
  Proc* p = h.Hostile("grab-dismiss", 92);
  CHECK(p && h.WaitSaw(p, {"READY"}), "the popup wasn't shown");
  h.c->key(KEY_LEFTCTRL, true);
  h.c->key(KEY_A, true);
  h.c->dismiss_popups(92);
  bool done = h.WaitSaw(p, {"ENTERS"}, 5000);
  h.c->key(KEY_A, false);
  h.c->key(KEY_LEFTCTRL, false);
  CHECK(done, "the popup was never closed");
  CHECK(Harness::Saw(p, {"KEYS 0"}), "the dismissed page saw a held key");
  CHECK(Harness::Saw(p, {"OFFERS 0"}),
        "the dismissed page was offered the clipboard");
  // (Round 3) Mutation: the quiet enter still sends modifiers, so the page
  // sees the Ctrl the user holds elsewhere.
  CHECK(Harness::Saw(p, {"MODS 0"}), "the dismissed page saw a held modifier");
  return true;
}

bool a_popup_made_again_on_the_same_surface_can_be_dismissed() {
  // Mutation: a new popup role keeps the old one's `dismissed`, so the second
  // dismiss skips it and it never closes.
  Harness h;
  h.c->set_size(90, 200, 200, 1);
  Proc* p = h.Hostile("popup-reuse", 90);
  CHECK(p && h.WaitSaw(p, {"OPEN 1"}), "the first popup wasn't shown");
  h.Pump(100);
  h.c->dismiss_popups(90);
  CHECK(h.WaitSaw(p, {"DONE 1"}, 3000), "the first popup wasn't closed");
  CHECK(h.WaitSaw(p, {"OPEN 2"}), "the second popup wasn't shown");
  h.Pump(100);
  h.c->dismiss_popups(90);
  CHECK(h.WaitSaw(p, {"DONE 2"}, 3000),
        "the popup made again on the same surface was never closed");
  return true;
}

bool a_popup_is_reported_inside_the_area_whatever_it_draws() {
  // Mutation: ReportMove reports the client's own window geometry, so the
  // popup's geometry is (-5000,-5000) 100000x100000.
  Harness h;
  h.c->set_size(89, 200, 150, 1);
  Proc* p = h.Hostile("wild-popup", 89);
  CHECK(p && h.WaitSaw(p, {"POPUP"}), "the popup wasn't shown");
  CHECK(h.WaitSaw(p, {"AFTER"}), "the client didn't go on drawing");
  uint32_t popup = h.Popup(89, false);  // closed by now, live or not
  CHECK(popup && h.views[popup].placed, "no popup was reported");
  const oc::ViewRect g = h.views[popup].geometry;
  h.Pump(200);
  printf("TEST popup geometry %d,%d %dx%d\n", g.x, g.y, g.width, g.height);
  CHECK(Inside(g, 200, 150),
        "popup geometry %d,%d %dx%d leaves [0,200]x[0,150]", g.x, g.y, g.width,
        g.height);
  CHECK(Harness::Saw(p, {"AFTER 1"}), "the popup wasn't sent popup_done");
  CHECK(h.views[popup].removed, "the popup is still shown after popup_done");
  CHECK(h.frames_by_view[popup] == h.frames_at_removal[popup],
        "%d frames of the popup after it was closed",
        h.frames_by_view[popup] - h.frames_at_removal[popup]);
  return true;
}

bool a_page_made_again_and_again_is_paced() {
  // Mutation: maps are paced only per surface, so a client that makes a new
  // wl_surface for each page is mapped every time (61 view_added).
  for (const char* mode : {"resurface", "retoplevel"}) {
    Harness h;  // 10 maps a second per surface, 20 per client
    h.c->set_size(88, 64, 64, 1);
    Proc* p = h.Hostile(mode, 88);
    CHECK(p, "%s: no client", mode);
    gint64 start = g_get_monotonic_time();
    CHECK(h.WaitSaw(p, {"RECREATED"}), "%s: the client didn't finish", mode);
    h.Pump(100);
    int seconds = (int)((g_get_monotonic_time() - start) / 1000000) + 1;
    printf("TEST %s: %d maps in %d s\n", mode, h.added_count[88], seconds);
    CHECK(h.added_count[88] <= 20 * seconds,
          "%s: %d maps in %d s, with 20 a second allowed per client", mode,
          h.added_count[88], seconds);
  }
  return true;
}

bool a_tall_narrow_buffer_is_charged_for_its_rows() {
  // Mutation: a copy is charged width*height*4 bytes only, so the 1x16384
  // buffer (64 KiB of pixels on 16384 rows 4096 bytes apart) is copied up to
  // 240 times a second within a 16 MiB budget.
  oc::Limits limits;
  limits.max_copy_bytes_per_second = 16 << 20;
  Harness h(limits);
  h.c->set_size(87, 64, 64, 1);
  Proc* p = h.Hostile("tall-stride", 87);
  CHECK(p, "no client");
  h.ResetStall();
  CHECK(h.WaitSaw(p, {"FLOODED"}), "the client didn't flood");
  h.Pump(200);
  printf("TEST tall buffer: %d copies, main loop blocked %lld ms at most\n",
         h.frames[87], (long long)(h.max_gap_us / 1000));
  CHECK(h.frames[87] >= 1 && h.frames[87] <= 2,
        "%d copies of 16384 scattered rows in the first second, with 16 MiB "
        "allowed",
        h.frames[87]);
  CHECK(h.max_gap_us < 1000000, "the main loop was blocked for %lld ms",
        (long long)(h.max_gap_us / 1000));
  return true;
}

bool a_page_binds_whatever_the_order_of_set_size_and_expect_area() {
  // Mutation: the area is decided only at set_app_id, so a page whose area
  // is expected and sized after that is closed.
  Harness h;
  Proc* late = h.Spawn(OC_HOSTILE_CLIENT, {"claim-wait", "86"}, {});
  Proc* reverse = h.Spawn(OC_HOSTILE_CLIENT, {"claim-wait", "85"}, {});
  Proc* never = h.Spawn(OC_HOSTILE_CLIENT, {"claim-wait", "84"}, {});
  CHECK(late && reverse && never, "no clients");
  for (Proc* p : {late, reverse, never})
    CHECK(h.WaitSaw(p, {"WAITING"}), "client %d didn't make its toplevel",
          p->client_id);
  h.Pump(100);  // their set_app_id has been handled
  h.c->expect_area(late->client_id, 86);
  h.c->set_size(86, 64, 64, 1);
  h.c->set_size(85, 64, 64, 1);
  h.c->expect_area(reverse->client_id, 85);
  h.c->set_size(84, 64, 64, 1);  // never expected for anyone
  for (Proc* p : {late, reverse, never})
    CHECK(h.WaitFor(
              [&] {
                return Harness::Saw(p, {"CLOSED"}) ||
                       Harness::Saw(p, {"SHOWN"});
              },
              kEventMs),
          "client %d didn't finish", p->client_id);
  CHECK(Harness::Saw(late, {"SHOWN"}),
        "expect_area then set_size after set_app_id: the page was closed");
  CHECK(Harness::Saw(reverse, {"SHOWN"}),
        "set_size then expect_area after set_app_id: the page was closed");
  CHECK(Harness::Saw(never, {"CLOSED"}),
        "a page in an area never expected for it was shown");
  CHECK(h.Toplevels(84) == 0, "area 84 has a page");
  return true;
}

struct Test {
  const char* name;
  bool (*run)();
};
#define TEST(name) {#name, name}
const Test kTests[] = {
    TEST(a_toplevel_gets_its_size_and_delivers_frames),
    TEST(two_toplevels_of_one_client_are_told_apart_by_area),
    TEST(a_toplevel_without_an_area_is_closed_and_never_reported),
    TEST(a_select_popup_stays_inside_the_area),
    TEST(the_wheel_scrolls_and_the_right_button_opens_the_context_menu),
    TEST(typing_reaches_the_focused_field),
    TEST(a_client_that_sends_garbage_is_dropped_and_the_compositor_goes_on),
    TEST(a_client_that_commits_without_waiting_is_paced_by_the_embedder),
    TEST(a_held_buffer_never_replaces_a_newer_frame),
    TEST(more_clients_than_the_limit_are_refused),
    TEST(
        a_client_that_exits_while_its_popup_has_the_keyboard_leaves_the_app_up),
    TEST(a_client_removed_while_its_popup_has_the_keyboard_leaves_the_app_up),
    TEST(a_page_is_shown_only_in_an_area_expected_for_its_client),
    TEST(copies_cost_pixels_not_stride),
    TEST(a_view_never_presented_is_copied_once),
    TEST(copies_are_capped_per_view_and_per_client),
    TEST(a_view_mapped_again_and_again_is_paced),
    TEST(cursor_copies_are_paced),
    TEST(the_clipboard_goes_only_to_the_focused_page_and_only_into_a_pipe),
    TEST(a_dismiss_in_an_unfocused_area_gives_no_keys_or_clipboard),
    TEST(a_popup_made_again_on_the_same_surface_can_be_dismissed),
    TEST(a_popup_is_reported_inside_the_area_whatever_it_draws),
    TEST(a_page_made_again_and_again_is_paced),
    TEST(a_tall_narrow_buffer_is_charged_for_its_rows),
    TEST(a_page_binds_whatever_the_order_of_set_size_and_expect_area),
};

}  // namespace

int main(int argc, char** argv) {
  setvbuf(stdout, nullptr, _IOLBF, 0);
  if (argc == 2 && strcmp(argv[1], "--list") == 0) {
    for (auto& t : kTests)
      printf("%s\n", t.name);
    return 0;
  }
  int failed = 0, ran = 0;
  for (auto& t : kTests) {
    bool wanted = argc == 1;
    for (int i = 1; i < argc; i++)
      if (strcmp(argv[i], t.name) == 0)
        wanted = true;
    if (!wanted)
      continue;
    ran++;
    g_failure.clear();
    printf("RUN  %s\n", t.name);
    bool ok = t.run();
    printf("%s %s%s%s\n", ok ? "PASS" : "FAIL", t.name, ok ? "" : ": ",
           g_failure.c_str());
    if (!ok)
      failed++;
  }
  if (ran == 0) {
    printf("no such test\n");
    return 2;
  }
  return failed ? 1 : 0;
}
