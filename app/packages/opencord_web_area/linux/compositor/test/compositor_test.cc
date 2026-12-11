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
      static_cast<Harness*>(d)->views[view].removed = true;
      printf("TEST view %u removed\n", view);
    };
    cb.frame = [](void* d, std::shared_ptr<oc::Frame> f) {
      auto* h = static_cast<Harness*>(d);
      h->frames[f->area]++;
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
    cb.client_gone = [](void* d, int id) {
      static_cast<Harness*>(d)->gone.push_back(id);
      printf("TEST client %d gone\n", id);
    };
    c = oc::Compositor::create(options, cb);
    // Wakes the loop so deadlines are seen.
    tick_ =
        g_timeout_add(20, [](gpointer) -> gboolean { return TRUE; }, nullptr);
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

  // Starts `program args` on a new private connection. Null on failure.
  Proc* Spawn(const char* program, const std::vector<std::string>& args) {
    int id = 0;
    int fd = c->add_client(&id);
    if (fd < 0)
      return nullptr;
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
    for (auto& [label, hash] : pages) {
      args.push_back(label);
      args.push_back(std::string("file://") + OC_TEST_PAGE + hash);
    }
    return Spawn(OC_TEST_CLIENT, args);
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

  // The newest live popup of `area`, or 0.
  uint32_t Popup(int64_t area) {
    uint32_t found = 0;
    for (uint32_t id : added_order) {
      const View& v = views[id];
      if (v.area == area && v.popup && !v.removed)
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
                         "object-flood"};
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
  Proc* flood = h.Spawn(OC_HOSTILE_CLIENT, {"flood"});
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
  // Mutation: the direct present keeps the held buffer, so B (held while A
  // waited) arrives after C when C is presented.
  Harness h;
  h.auto_present = false;
  h.c->set_size(98, 64, 64, 1);
  Proc* p = h.Spawn(OC_HOSTILE_CLIENT, {"stale"});
  CHECK(p, "no client");
  CHECK(h.WaitFor([&] { return Harness::Saw(p, {"COMMITTED"}); }, kEventMs),
        "the client didn't commit A, B and C");
  h.Pump(200);
  CHECK(h.frames[98] == 2, "%d frames before C was presented, not 2 (A, C)",
        h.frames[98]);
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
