// The remote engine's tests (Linux compositor pages plan, Task 3): the real
// helper running the real page library (oc_webkit.cc) on a compositor made
// by the harness, driven through remote_engine_api() as the plugin will.
// Pages are served through the plugin scheme from files beside this one.
// The hostile helper (hostile_helper.c) stands in for a helper whose web
// content has taken it over.
#include <signal.h>
#include <sys/socket.h>
#include <sys/types.h>

#include <fstream>
#include <set>
#include <sstream>

#include "harness.h"
#include "oc_remote_engine.h"

namespace octest {
namespace {

constexpr const char* kOrigin = "opencord-plugin://test";
constexpr const char* kEntry = "opencord-plugin://test/remote_page.html";
// The bridge's half the tests need: what the app posts comes back.
constexpr const char* kInitScript =
    "window.__opencordReceive = (m) => "
    "window.webkit.messageHandlers.opencord.postMessage("
    "JSON.stringify({t: 'echo', m}));";
constexpr size_t kBigLength = 3 * 1024 * 1024;  // three frames' worth

std::string FileText(const std::string& path) {
  std::ifstream in(path, std::ios::binary);
  std::stringstream all;
  all << in.rdbuf();
  return all.str();
}

std::string TestDir() {
  std::string page = OC_TEST_PAGE;
  return page.substr(0, page.rfind('/'));
}

// What the engine told the plugin.
struct Recorder {
  const OcWebApi* api = nullptr;
  std::map<int64_t, OcWeb*> webs;
  std::map<int64_t, int> loaded, gone, created;
  std::map<int64_t, std::vector<std::string>> messages, fetches, failed;
  bool serve = true;  // answer fetches from the test's files
};

Recorder* Rec(void* ctx) { return static_cast<Recorder*>(ctx); }

void Serve(Recorder* r, int64_t area, uint64_t id, const std::string& url) {
  OcWeb* web = r->webs.count(area) ? r->webs[area] : nullptr;
  if (!web) return;
  const std::string prefix = std::string(kOrigin) + "/";
  std::string path = url.compare(0, prefix.size(), prefix) == 0
                         ? url.substr(prefix.size())
                         : "";
  if (path == "big.txt") {
    std::string big(kBigLength - 3, 'a');
    for (size_t i = 0; i < big.size(); i++) big[i] = 'a' + i % 26;
    big += "END";
    const char* names[] = {"Content-Type", "X-Test"};
    const char* values[] = {"text/plain", "through-the-channel"};
    r->api->answer_fetch(web, id, 200, names, values, 2,
                         reinterpret_cast<const uint8_t*>(big.data()),
                         big.size(), nullptr, -1, 0);
    return;
  }
  if (path == "remote_page.html") {
    std::string body = FileText(TestDir() + "/remote_page.html");
    const char* names[] = {"Content-Type"};
    const char* values[] = {"text/html"};
    r->api->answer_fetch(web, id, 200, names, values, 1,
                         reinterpret_cast<const uint8_t*>(body.data()),
                         body.size(), nullptr, -1, 0);
    return;
  }
  r->api->answer_fetch(web, id, 404, nullptr, nullptr, 0, nullptr, 0, nullptr,
                       -1, 0);
}

const OcWebEvents kEvents = {
    // fetch
    [](void* ctx, int64_t area, uint64_t id, const char* url, const char*,
       int) {
      Rec(ctx)->fetches[area].push_back(url);
      printf("TEST fetch %lld %s\n", (long long)area, url);
      if (Rec(ctx)->serve) Serve(Rec(ctx), area, id, url);
    },
    // loaded
    [](void* ctx, int64_t area) {
      Rec(ctx)->loaded[area]++;
      printf("TEST loaded %lld\n", (long long)area);
    },
    // load_failed
    [](void*, int64_t area, const char* message) {
      printf("TEST load failed %lld: %s\n", (long long)area, message);
    },
    // process_gone
    [](void* ctx, int64_t area) {
      Rec(ctx)->gone[area]++;
      printf("TEST process gone %lld\n", (long long)area);
    },
    // navigation_blocked
    [](void*, int64_t area, const char* url) {
      printf("TEST navigation blocked %lld %s\n", (long long)area, url);
    },
    // open_link
    [](void*, int64_t, const char*, int64_t) {},
    // message
    [](void* ctx, int64_t area, const char* json, int64_t) {
      std::string text(json);
      printf("TEST message %lld %s\n", (long long)area,
             text.substr(0, 160).c_str());
      Rec(ctx)->messages[area].push_back(std::move(text));
    },
    // dialog
    [](void*, int64_t, uint64_t, const char*, const char*, const char*) {},
    // choose_files
    [](void*, int64_t, uint64_t, const char* const*, int, int) {},
    // focus
    [](void*, int64_t, int) {},
    // shortcut
    [](void*, int64_t, int) {},
};

bool SawMessage(Recorder& r, int64_t area,
                const std::vector<std::string>& parts) {
  for (auto& m : r.messages[area]) {
    bool all = true;
    for (auto& p : parts)
      if (m.find(p) == std::string::npos) all = false;
    if (all) return true;
  }
  return false;
}

// The live helper processes this test process started (children whose
// command is `name`, truncated as the kernel keeps it), zombies included.
std::vector<pid_t> Children(const std::string& program) {
  std::string name = program.substr(program.rfind('/') + 1).substr(0, 15);
  std::vector<pid_t> found;
  GDir* dir = g_dir_open("/proc", 0, nullptr);
  if (!dir) return found;
  const gchar* entry;
  while ((entry = g_dir_read_name(dir))) {
    if (!g_ascii_isdigit(entry[0])) continue;
    std::string stat = FileText(std::string("/proc/") + entry + "/stat");
    size_t open = stat.find('('), close = stat.rfind(')');
    if (open == std::string::npos || close == std::string::npos) continue;
    std::string comm = stat.substr(open + 1, close - open - 1);
    int ppid = 0;
    char state = 0;
    if (sscanf(stat.c_str() + close + 1, " %c %d", &state, &ppid) != 2)
      continue;
    if (ppid == getpid() && comm == name) found.push_back(atoi(entry));
  }
  g_dir_close(dir);
  return found;
}

// The engine on a harness's compositor, and where its plugins keep data.
class Remote {
 public:
  explicit Remote(const std::string& helper = OC_WEB_HELPER)
      : helper_(helper) {
    char tmpl[] = "/tmp/oc-remote-test-XXXXXX";
    root_ = mkdtemp(tmpl) ? tmpl : "/tmp";
    // The helper keeps the app's XDG_RUNTIME_DIR: an empty one of the
    // test's own, so nothing of the real desktop is in reach.
    std::string runtime = root_ + "/runtime";
    g_mkdir_with_parents(runtime.c_str(), 0700);
    g_setenv("XDG_RUNTIME_DIR", runtime.c_str(), TRUE);
    engine = remote_engine_new(h.c.get(), helper, OC_WEB_LIBRARY);
    api = engine ? remote_engine_api(engine) : nullptr;
    rec.api = api;
    if (engine) {
      RemoteEngineHooks hooks;
      hooks.data = &rec;
      hooks.created = [](void* d, int64_t area) { Rec(d)->created[area]++; };
      hooks.failed = [](void* d, int64_t area, const char* why) {
        printf("TEST failed %lld: %s\n", (long long)area, why);
        Rec(d)->failed[area].push_back(why);
      };
      remote_engine_set_hooks(engine, hooks);
    }
  }

  ~Remote() {
    for (auto& [area, web] : rec.webs)
      if (web && api) api->destroy(web);
    rec.webs.clear();
    if (engine) remote_engine_free(engine);
    // The helpers stop (SIGTERM, SIGKILL in 2 s) and are reaped on this
    // main context.
    h.WaitFor([&] { return Children(helper_).empty(); }, 5000);
    std::string rm = "rm -rf '" + root_ + "'";
    if (root_.rfind("/tmp/oc-remote-test-", 0) == 0) (void)!system(rm.c_str());
  }

  std::string Dir(const std::string& id) { return root_ + "/" + id; }

  // A page of plugin `dir` in `area`, sized w×h, as the plugin will open
  // it: set_size before the first set_frame. Null with `*error`.
  OcWeb* Open(int64_t area, const std::string& dir, std::string* error,
              int w = 400, int hh = 300) {
    h.c->set_size(area, w, hh, 1);
    h.expected_size[area] = {w, hh};
    char* why = nullptr;
    OcWeb* web = api->create(nullptr, area, Dir(dir).c_str(), kOrigin, kEntry,
                             kInitScript, 1, nullptr, 0, &kEvents, &rec, &why);
    if (!web) {
      if (error) *error = why ? why : "(no error)";
      g_free(why);
      return nullptr;
    }
    g_free(why);
    rec.webs[area] = web;
    api->set_frame(web, 0, 0, w, hh, 0, 0, w, hh, 1, 0, 0, 1);
    return web;
  }

  void Close(int64_t area) {
    auto it = rec.webs.find(area);
    if (it == rec.webs.end()) return;
    api->destroy(it->second);
    rec.webs.erase(it);
  }

  bool Loaded(int64_t area) {
    return h.WaitFor(
        [&] { return rec.loaded[area] >= 1 && SawMessage(rec, area, {"page"}); },
        kStartMs);
  }

  Harness h;
  RemoteEngine* engine = nullptr;
  const OcWebApi* api = nullptr;
  Recorder rec;

 private:
  std::string helper_;
  std::string root_;
};

// ---------------------------------------------------------------------------

bool a_page_made_through_the_remote_engine_loads_and_draws() {
  // Mutation: the helper never shows the page's window (no
  // gtk_widget_show at set_frame), so no frame arrives for the area.
  Remote r;
  CHECK(r.api, "no engine");
  std::string error;
  CHECK(r.Open(31, "plugin-a", &error), "create failed: %s", error.c_str());
  CHECK(r.h.WaitFor([&] { return r.rec.created[31] == 1; }, kStartMs),
        "the helper didn't say it made the page");
  CHECK(r.Loaded(31), "the page didn't load");
  CHECK(r.h.WaitFor([&] { return r.h.frames[31] >= 5; }, kStartMs),
        "area 31 got %d frames", r.h.frames[31]);
  CHECK(r.h.Toplevels(31) == 1, "area 31 has %d toplevels",
        r.h.Toplevels(31));
  CHECK(r.h.wrong_size[31] == 0, "%d frames weren't 400x300",
        r.h.wrong_size[31]);
  CHECK(SawMessage(r.rec, 31, {"\"w\":400", "\"h\":300"}),
        "the page doesn't see 400x300");
  CHECK(r.rec.failed[31].empty(), "the page failed");
  return true;
}

bool a_fetch_is_answered_through_the_channel() {
  // Mutation: the helper passes answer_fetch's body on as empty (length
  // 0), so the page is blank: it never posts its marker.
  Remote r;
  CHECK(r.api, "no engine");
  std::string error;
  CHECK(r.Open(32, "plugin-a", &error), "create failed: %s", error.c_str());
  CHECK(r.h.WaitFor(
            [&] {
              return SawMessage(r.rec, 32, {"\"marker\":\"served-from-file\""});
            },
            kStartMs),
        "the page served through the channel didn't run");
  CHECK(r.rec.fetches[32].size() >= 1 && r.rec.fetches[32][0] == kEntry,
        "the first fetch wasn't the entry page");
  // 3 MiB: the answer travels in pieces.
  CHECK(r.h.WaitFor([&] { return SawMessage(r.rec, 32, {"\"t\":\"big\""}); },
                    kEventMs),
        "the big body never arrived");
  char len[64];
  snprintf(len, sizeof(len), "\"len\":%zu", kBigLength);
  CHECK(SawMessage(r.rec, 32,
                   {"\"status\":200", "\"header\":\"through-the-channel\"", len,
                    "\"tail\":\"END\""}),
        "the big body arrived wrong");
  return true;
}

bool the_page_bridge_carries_messages_both_ways() {
  // Mutation: the remote engine's post sends nothing, so the page never
  // echoes.
  Remote r;
  CHECK(r.api, "no engine");
  std::string error;
  OcWeb* web = r.Open(33, "plugin-a", &error);
  CHECK(web, "create failed: %s", error.c_str());
  CHECK(r.Loaded(33), "the page didn't load");  // page → app
  r.api->post(web, "{\"ping\":42,\"text\":\"h\\u00e9llo \\\"q\\\"\"}");
  CHECK(r.h.WaitFor(
            [&] {
              return SawMessage(r.rec, 33,
                                {"\"t\":\"echo\"", "\"ping\":42",
                                 "\"text\":\"h\xc3\xa9llo \\\"q\\\"\""});
            },
            kEventMs),
        "the post didn't come back through the page");
  return true;
}

bool two_pages_of_one_storage_dir_share_one_helper() {
  // Mutation: helpers are found by area, not by storage directory, so the
  // second page of plugin-a starts a second helper.
  Remote r;
  CHECK(r.api, "no engine");
  std::string error;
  CHECK(r.Open(34, "plugin-a", &error), "create failed: %s", error.c_str());
  CHECK(r.Open(35, "plugin-a", &error), "create failed: %s", error.c_str());
  CHECK(r.Loaded(34) && r.Loaded(35), "the pages didn't load");
  CHECK(r.h.WaitFor([&] { return r.h.frames[34] >= 2 && r.h.frames[35] >= 2; },
                    kStartMs),
        "frames: %d and %d", r.h.frames[34], r.h.frames[35]);
  auto one = Children(OC_WEB_HELPER);
  CHECK(one.size() == 1, "%zu helpers for one plugin", one.size());
  CHECK(r.Open(36, "plugin-b", &error), "create failed: %s", error.c_str());
  CHECK(r.Loaded(36), "plugin-b's page didn't load");
  auto two = Children(OC_WEB_HELPER);
  CHECK(two.size() == 2, "%zu helpers for two plugins", two.size());
  // The last page of plugin-a closed: its helper stops.
  r.Close(34);
  r.Close(35);
  CHECK(r.h.WaitFor([&] { return Children(OC_WEB_HELPER).size() == 1; },
                    5000),
        "plugin-a's helper outlived its pages");
  return true;
}

bool a_killed_helper_ends_its_pages_and_the_next_create_starts_a_new_one() {
  // Mutation: the engine doesn't watch its helpers (no wait on the child,
  // no end of the channel noticed), so no process_gone arrives.
  Remote r;
  CHECK(r.api, "no engine");
  std::string error;
  OcWeb* a = r.Open(37, "plugin-a", &error);
  CHECK(a && r.Open(38, "plugin-a", &error), "create failed: %s",
        error.c_str());
  CHECK(r.Loaded(37) && r.Loaded(38), "the pages didn't load");
  auto helpers = Children(OC_WEB_HELPER);
  CHECK(helpers.size() == 1, "%zu helpers", helpers.size());
  kill(helpers[0], SIGKILL);
  CHECK(r.h.WaitFor([&] { return r.rec.gone[37] == 1 && r.rec.gone[38] == 1; },
                    kEventMs),
        "process_gone: %d and %d", r.rec.gone[37], r.rec.gone[38]);
  // Its pages are dead: calls do nothing, and a snapshot answers at once.
  r.api->post(a, "{}");
  r.api->reload(a);
  int answers = 0;
  r.api->snapshot(
      a,
      [](void* user, const uint8_t* bgra, int, int, int) {
        (*static_cast<int*>(user)) += bgra ? 100 : 1;
      },
      &answers);
  CHECK(answers == 1, "a dead page's snapshot answered %d", answers);
  r.Close(37);
  r.Close(38);
  CHECK(r.h.WaitFor([&] { return Children(OC_WEB_HELPER).empty(); }, 5000),
        "the killed helper wasn't reaped");
  CHECK(r.Open(39, "plugin-a", &error), "create failed: %s", error.c_str());
  CHECK(r.Loaded(39), "the next page didn't load");
  auto again = Children(OC_WEB_HELPER);
  CHECK(again.size() == 1 && again[0] != helpers[0],
        "no new helper for the next page");
  CHECK(r.rec.gone[37] == 1 && r.rec.gone[38] == 1,
        "process_gone came more than once");
  return true;
}

bool a_helper_that_cant_start_is_an_error_from_create() {
  // Mutation: create ignores the spawn's failure and returns a page, so
  // there is a handle and no error.
  Remote r("/nonexistent/opencord_web_helper");
  CHECK(r.api, "no engine");
  std::string error;
  OcWeb* web = r.Open(40, "plugin-a", &error);
  CHECK(!web, "create made a page with no helper");
  CHECK(error.find("/nonexistent/opencord_web_helper") != std::string::npos,
        "the error doesn't say which helper: %s", error.c_str());
  // The compositor's slot for it was given back: all 16 clients still fit.
  std::vector<std::pair<int, int>> taken;  // id, fd
  for (int i = 0; i < 32; i++) {
    int id = 0;
    int fd = r.h.c->add_client(&id);
    if (fd < 0) break;
    taken.push_back({id, fd});
  }
  const size_t fit = taken.size();
  for (auto& [id, fd] : taken) {
    r.h.c->remove_client(id);
    close(fd);
  }
  CHECK(fit == 16, "%zu clients fit after the failed create, not 16", fit);
  return true;
}

bool the_helper_refuses_to_run_off_wayland() {
  // Mutation: the helper's Wayland checks (GDK_BACKEND, WAYLAND_SOCKET, the
  // display GDK opened) taken out, so on X11 it starts, says it's ready and
  // runs on.
  Harness h;
  int fds[2];
  CHECK(socketpair(AF_UNIX, SOCK_STREAM | SOCK_CLOEXEC, 0, fds) == 0,
        "no socketpair");
  GSubprocessLauncher* launcher = g_subprocess_launcher_new(
      (GSubprocessFlags)(G_SUBPROCESS_FLAGS_STDERR_PIPE));
  g_subprocess_launcher_take_fd(launcher, fds[1], 5);
  g_subprocess_launcher_unsetenv(launcher, "WAYLAND_SOCKET");
  // Its own process group, so xvfb-run's Xvfb can be stopped with it.
  g_subprocess_launcher_set_child_setup(
      launcher, [](gpointer) { setpgid(0, 0); }, nullptr, nullptr);
  // The command Global Constraints gives for anything that opens a window.
  const char* argv[] = {"env",        "-u",           "WAYLAND_DISPLAY",
                        "-u",         "DISPLAY",      "GDK_BACKEND=x11",
                        "xvfb-run",   "-a",           OC_WEB_HELPER,
                        "--control-fd", "5",          "--library",
                        OC_WEB_LIBRARY, nullptr};
  GError* error = nullptr;
  GSubprocess* p = g_subprocess_launcher_spawnv(launcher, argv, &error);
  g_object_unref(launcher);
  CHECK(p, "spawn: %s", error ? error->message : "?");
  bool done = false;
  g_subprocess_wait_async(
      p, nullptr,
      [](GObject*, GAsyncResult*, gpointer d) { *static_cast<bool*>(d) = true; },
      &done);
  bool exited = h.WaitFor([&] { return done; }, 30000);
  if (!exited) {
    // xvfb-run, Xvfb and the helper: SIGTERM lets Xvfb remove its lock.
    pid_t group = atoi(g_subprocess_get_identifier(p));
    kill(-group, SIGTERM);
    if (!h.WaitFor([&] { return done; }, 5000)) kill(-group, SIGKILL);
    h.WaitFor([&] { return done; }, 5000);
    h.Pump(500);  // Xvfb's own exit
  }
  char buf[4096];
  ssize_t n = recv(fds[0], buf, sizeof(buf), MSG_DONTWAIT);
  close(fds[0]);
  std::string err;
  GBytes* bytes = nullptr;
  g_subprocess_communicate(p, nullptr, nullptr, nullptr, &bytes, nullptr);
  if (bytes) {
    gsize size = 0;
    const char* data = (const char*)g_bytes_get_data(bytes, &size);
    err.assign(data, size);
    g_bytes_unref(bytes);
  }
  int status = exited && g_subprocess_get_if_exited(p)
                   ? g_subprocess_get_exit_status(p)
                   : -1;
  g_object_unref(p);
  printf("TEST helper on X11: exit %d, %zd bytes on its channel, stderr: %s\n",
         status, n, err.c_str());
  CHECK(exited, "the helper ran on under X11");
  CHECK(status == 2, "the helper exited %d, not 2", status);
  CHECK(n <= 0, "the helper said something on its channel");
  CHECK(err.find("Wayland") != std::string::npos,
        "the helper didn't say why");
  return true;
}

// Starts a hostile helper page in `mode` (hostile_helper.c reads it from
// OC_HOSTILE_MODE, which the helper inherits from the app).
OcWeb* Hostile(Remote& r, const char* mode, int64_t area, const char* dir) {
  g_setenv("OC_HOSTILE_MODE", mode, TRUE);
  std::string error;
  OcWeb* web = r.Open(area, dir, &error, 64, 64);
  g_unsetenv("OC_HOSTILE_MODE");
  if (!web) printf("TEST hostile create: %s\n", error.c_str());
  return web;
}

bool a_helper_message_over_the_size_is_dropped_and_the_helper_ended() {
  // Mutation: kMaxFrame (oc_control.h) unlimited, so the 2 MiB frame is
  // taken: its message reaches events->message and the helper stays.
  Remote r(OC_HOSTILE_HELPER);
  CHECK(r.api, "no engine");
  CHECK(Hostile(r, "oversize", 41, "plugin-a"), "no page");
  CHECK(r.h.WaitFor([&] { return r.rec.gone[41] == 1; }, kEventMs),
        "the helper that sent 2 MiB in one frame wasn't ended");
  CHECK(r.rec.messages[41].empty(), "its message got through (%zu bytes)",
        r.rec.messages[41].empty() ? 0 : r.rec.messages[41][0].size());
  CHECK(!r.rec.failed[41].empty() &&
            r.rec.failed[41][0].find("frame") != std::string::npos,
        "the failure doesn't say why");
  CHECK(r.h.WaitFor([&] { return Children(OC_HOSTILE_HELPER).empty(); }, 5000),
        "the helper is still running");
  // The app goes on: the next page starts a new helper.
  r.Close(41);
  CHECK(Hostile(r, "polite", 42, "plugin-a"), "no second page");
  CHECK(r.h.WaitFor([&] { return SawMessage(r.rec, 42, {"polite"}); },
                    kEventMs),
        "the next helper's message didn't arrive");
  return true;
}

bool a_helper_that_breaks_the_rules_is_ended() {
  // Mutation: Parse's depth limit taken out (kMaxDepth unchecked), so the
  // message nested 100000 deep overflows the app's stack.
  Remote r(OC_HOSTILE_HELPER);
  CHECK(r.api, "no engine");
  const char* modes[] = {"garbage", "deep", "bad-types", "too-many-pieces",
                         "nul-in-string", "many-values"};
  int64_t area = 50;
  for (const char* mode : modes) {
    printf("TEST mode %s\n", mode);
    CHECK(Hostile(r, mode, area, mode), "no page for %s", mode);
    CHECK(r.h.WaitFor([&] { return r.rec.gone[area] == 1; }, kEventMs),
          "%s: the helper wasn't ended", mode);
    CHECK(r.rec.messages[area].empty(), "%s: its message got through", mode);
    r.Close(area);
    area++;
  }
  CHECK(r.h.WaitFor([&] { return Children(OC_HOSTILE_HELPER).empty(); }, 5000),
        "a hostile helper is still running");
  return true;
}

bool a_helper_cant_speak_for_another_helpers_page() {
  // Mutation: events find their page by area among every helper's pages,
  // not the sender's own, so plugin-b's helper posts into plugin-a's page.
  Remote r(OC_HOSTILE_HELPER);
  CHECK(r.api, "no engine");
  CHECK(Hostile(r, "polite", 60, "plugin-a"), "no page in area 60");
  CHECK(r.h.WaitFor([&] { return SawMessage(r.rec, 60, {"polite"}); },
                    kEventMs),
        "the polite helper's message didn't arrive");
  const int loaded = r.rec.loaded[60];
  // This one sends events for area 60 (its own area - 1).
  CHECK(Hostile(r, "foreign", 61, "plugin-b"), "no page in area 61");
  CHECK(r.h.WaitFor([&] { return SawMessage(r.rec, 61, {"foreign-done"}); },
                    kEventMs),
        "the foreign helper didn't finish");
  CHECK(!SawMessage(r.rec, 60, {"foreign"}),
        "plugin-b's helper posted into plugin-a's page");
  CHECK(r.rec.loaded[60] == loaded && r.rec.gone[60] == 0,
        "plugin-b's helper sent events for plugin-a's page");
  return true;
}

bool a_plugin_reopened_while_its_helper_closes_waits_for_it() {
  // Mutation: the next helper is spawned at once, not when the closing one
  // has exited, so two helpers run on plugin-a's directory together.
  Remote r;
  CHECK(r.api, "no engine");
  std::string error;
  CHECK(r.Open(62, "plugin-a", &error), "create failed: %s", error.c_str());
  CHECK(r.Loaded(62), "the first page didn't load");
  auto first = Children(OC_WEB_HELPER);
  CHECK(first.size() == 1, "%zu helpers", first.size());
  r.Close(62);  // its helper is told to stop (SIGTERM)
  CHECK(r.Open(63, "plugin-a", &error), "create failed: %s", error.c_str());
  // Nothing has been pumped: the closing helper is at least a zombie still.
  auto now = Children(OC_WEB_HELPER);
  CHECK(now.size() == 1 && now[0] == first[0],
        "%zu helpers on one directory while the first one closes", now.size());
  CHECK(r.h.WaitFor([&] { return r.rec.created[63] == 1; }, kStartMs),
        "the waiting page was never made");
  CHECK(r.Loaded(63), "the waiting page didn't load");
  auto after = Children(OC_WEB_HELPER);
  CHECK(after.size() == 1 && after[0] != first[0],
        "the page isn't in a new helper (%zu)", after.size());
  CHECK(r.h.WaitFor([&] { return r.h.frames[63] >= 2; }, kStartMs),
        "the waiting page doesn't draw");
  return true;
}

const std::vector<Test> kRemoteTests = {
    TEST(a_page_made_through_the_remote_engine_loads_and_draws),
    TEST(a_fetch_is_answered_through_the_channel),
    TEST(the_page_bridge_carries_messages_both_ways),
    TEST(two_pages_of_one_storage_dir_share_one_helper),
    TEST(a_killed_helper_ends_its_pages_and_the_next_create_starts_a_new_one),
    TEST(a_helper_that_cant_start_is_an_error_from_create),
    TEST(the_helper_refuses_to_run_off_wayland),
    TEST(a_helper_message_over_the_size_is_dropped_and_the_helper_ended),
    TEST(a_helper_that_breaks_the_rules_is_ended),
    TEST(a_helper_cant_speak_for_another_helpers_page),
    TEST(a_plugin_reopened_while_its_helper_closes_waits_for_it),
};

}  // namespace

const std::vector<Test>& RemoteTests() {
  return kRemoteTests;
}

}  // namespace octest
