// The remote engine's tests (Linux compositor pages plan, Task 3): the real
// helper running the real page library (oc_webkit.cc) on a compositor made
// by the harness, driven through remote_engine_api() as the plugin will.
// Pages are served through the plugin scheme from files beside this one.
// The hostile helper (hostile_helper.c) stands in for a helper whose web
// content has taken it over.
#include <signal.h>
#include <sys/socket.h>
#include <sys/types.h>
#include <unistd.h>

#include <fstream>
#include <set>
#include <sstream>

#include "harness.h"
#include "oc_control.h"
#include "oc_remote_engine.h"

using oc::control::Json;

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
  // The signal that ended the helper, with each `failed` (0: none).
  std::map<int64_t, std::vector<int>> signals;
  // `released` hooks by storage dir, and how many helper processes of
  // `watch` still existed (reaped or not) when each came.
  std::map<std::string, int> released;
  std::map<std::string, size_t> alive_at_release;
  std::string watch;
  bool serve = true;  // answer fetches from the test's files
};

std::vector<pid_t> Children(const std::string& program);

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
  if (path == "mid.bin") {
    std::vector<uint8_t> body(size_t{20} << 20, 'm');
    r->api->answer_fetch(web, id, 200, nullptr, nullptr, 0, body.data(),
                         body.size(), nullptr, -1, 0);
    return;
  }
  if (path == "cap.bin" || path == "over.bin") {
    // At the fetch-body cap, and one byte over it.
    size_t size = oc::control::kMaxFetchBody + (path == "over.bin" ? 1 : 0);
    std::vector<uint8_t> body(size, 'b');
    r->api->answer_fetch(web, id, 200, nullptr, nullptr, 0, body.data(),
                         body.size(), nullptr, -1, 0);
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

// Every process under `root` (not itself), with its command.
std::vector<std::pair<pid_t, std::string>> Descendants(pid_t root) {
  std::map<pid_t, std::pair<pid_t, std::string>> all;  // pid → ppid, comm
  GDir* dir = g_dir_open("/proc", 0, nullptr);
  const gchar* entry;
  while (dir && (entry = g_dir_read_name(dir))) {
    if (!g_ascii_isdigit(entry[0])) continue;
    std::string stat = FileText(std::string("/proc/") + entry + "/stat");
    size_t open = stat.find('('), close = stat.rfind(')');
    if (open == std::string::npos || close == std::string::npos) continue;
    char state = 0;
    int ppid = 0;
    if (sscanf(stat.c_str() + close + 1, " %c %d", &state, &ppid) != 2)
      continue;
    all[atoi(entry)] = {ppid, stat.substr(open + 1, close - open - 1)};
  }
  if (dir) g_dir_close(dir);
  std::vector<std::pair<pid_t, std::string>> found;
  std::vector<pid_t> todo = {root};
  while (!todo.empty()) {
    pid_t parent = todo.back();
    todo.pop_back();
    for (auto& [pid, info] : all)
      if (info.first == parent) {
        found.push_back({pid, info.second});
        todo.push_back(pid);
      }
  }
  return found;
}

// fd → what it is (`socket:[123]`, a path...) for a process.
std::map<int, std::string> Fds(pid_t pid) {
  std::map<int, std::string> fds;
  std::string base = "/proc/" + std::to_string(pid) + "/fd";
  GDir* dir = g_dir_open(base.c_str(), 0, nullptr);
  const gchar* entry;
  while (dir && (entry = g_dir_read_name(dir))) {
    gchar* target = g_file_read_link((base + "/" + entry).c_str(), nullptr);
    if (target) fds[atoi(entry)] = target;
    g_free(target);
  }
  if (dir) g_dir_close(dir);
  return fds;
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
      hooks.failed = [](void* d, int64_t area, const char* why, int signal) {
        printf("TEST failed %lld (signal %d): %s\n", (long long)area, signal,
               why);
        Rec(d)->failed[area].push_back(why);
        Rec(d)->signals[area].push_back(signal);
      };
      hooks.released = [](void* d, const char* dir) {
        printf("TEST released %s\n", dir);
        Recorder* r = Rec(d);
        r->released[dir]++;
        r->alive_at_release[dir] =
            r->watch.empty() ? 0 : Children(r->watch).size();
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
  // Both streams in one pipe: Ubuntu's xvfb-run runs its command with 2>&1.
  GSubprocessLauncher* launcher = g_subprocess_launcher_new(
      (GSubprocessFlags)(G_SUBPROCESS_FLAGS_STDOUT_PIPE |
                         G_SUBPROCESS_FLAGS_STDERR_MERGE));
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
  std::string out;
  GBytes* bytes = nullptr;
  g_subprocess_communicate(p, nullptr, nullptr, &bytes, nullptr, nullptr);
  if (bytes) {
    gsize size = 0;
    const char* data = (const char*)g_bytes_get_data(bytes, &size);
    out.assign(data, size);
    g_bytes_unref(bytes);
  }
  int status = exited && g_subprocess_get_if_exited(p)
                   ? g_subprocess_get_exit_status(p)
                   : -1;
  g_object_unref(p);
  printf("TEST helper on X11: exit %d, %zd bytes on its channel, output: %s\n",
         status, n, out.c_str());
  CHECK(exited, "the helper ran on under X11");
  CHECK(status == 2, "the helper exited %d, not 2", status);
  CHECK(n <= 0, "the helper said something on its channel");
  CHECK(out.find("Wayland") != std::string::npos,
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

bool a_directory_is_released_only_once_its_helper_has_exited() {
  // Mutation: no `released` from StartWaiting → the plugin never learns
  // that its floating fallback may open WebKit on the directory.
  {
    Remote r;
    CHECK(r.api, "no engine");
    r.rec.watch = OC_WEB_HELPER;
    std::string error;
    CHECK(r.Open(64, "plugin-a", &error), "create failed: %s", error.c_str());
    CHECK(r.Loaded(64), "the page didn't load");
    const std::string dir = r.Dir("plugin-a");
    CHECK(remote_engine_dir_busy(r.engine, dir), "a running helper isn't busy");
    auto running = Children(OC_WEB_HELPER);
    auto pids = remote_engine_helper_pids(r.engine);
    CHECK(running.size() == 1 && pids.size() == 1 && pids[0] == running[0],
          "the engine names %zu helpers, %zu run", pids.size(), running.size());
    r.Close(64);  // SIGTERM: closing, not reaped
    CHECK(remote_engine_dir_busy(r.engine, dir), "a closing helper isn't busy");
    CHECK(r.rec.released[dir] == 0, "released before the helper exited");
    CHECK(remote_engine_helper_pids(r.engine).size() == 1,
          "a closing helper isn't named");
    CHECK(r.h.WaitFor([&] { return r.rec.released[dir] == 1; }, 5000),
          "the directory was never released");
    CHECK(r.rec.alive_at_release[dir] == 0,
          "released while %zu helper processes existed",
          r.rec.alive_at_release[dir]);
    CHECK(!remote_engine_dir_busy(r.engine, dir), "still busy once released");
  }
  // A helper ended for breaking the rules: failed, then released once the
  // killed process is reaped.
  Remote r(OC_HOSTILE_HELPER);
  CHECK(r.api, "no engine");
  r.rec.watch = OC_HOSTILE_HELPER;
  CHECK(Hostile(r, "garbage", 65, "plugin-b"), "no page");
  const std::string dir = r.Dir("plugin-b");
  CHECK(r.h.WaitFor([&] { return !r.rec.failed[65].empty(); }, kEventMs),
        "the hostile helper wasn't ended");
  CHECK(r.h.WaitFor([&] { return r.rec.released[dir] == 1; }, 5000),
        "the hostile helper's directory was never released");
  CHECK(r.rec.alive_at_release[dir] == 0,
        "released while %zu hostile helpers existed",
        r.rec.alive_at_release[dir]);
  return true;
}

bool a_helper_ended_by_a_signal_says_which() {
  // Mutation: Die's signal passed as 0 (oc_remote_engine.cc, OnExited and
  // the channel's end) → the plugin can't tell a sandbox that couldn't
  // start (SIGTRAP, from g_error) from any other death. Fails if `failed`
  // doesn't carry the signal that ended the helper, before or after
  // `created`, or carries one for a helper that exited.
  Remote r(OC_HOSTILE_HELPER);
  CHECK(r.api, "no engine");
  struct Case {
    const char* mode;
    int64_t area;
    int signal;
    int created;
    const char* why;
  } cases[] = {
      {"trap-after-created", 91, SIGTRAP, 1, "on signal 5"},
      {"trap-before-created", 92, SIGTRAP, 0, "on signal 5"},
      {"exit-after-created", 93, 0, 1, "exited with 7"},
  };
  for (const Case& c : cases) {
    printf("TEST mode %s\n", c.mode);
    CHECK(Hostile(r, c.mode, c.area, c.mode), "%s: no page", c.mode);
    CHECK(r.h.WaitFor([&] { return r.rec.gone[c.area] == 1; }, kEventMs),
          "%s: the page wasn't ended", c.mode);
    CHECK(r.rec.created[c.area] == c.created, "%s: %d created hooks", c.mode,
          r.rec.created[c.area]);
    CHECK(r.rec.signals[c.area].size() == 1 &&
              r.rec.signals[c.area][0] == c.signal,
          "%s: the signal is %d, not %d", c.mode,
          r.rec.signals[c.area].empty() ? -1 : r.rec.signals[c.area][0],
          c.signal);
    CHECK(r.rec.failed[c.area][0].find(c.why) != std::string::npos,
          "%s: the failure is %s", c.mode, r.rec.failed[c.area][0].c_str());
    r.Close(c.area);
  }
  return true;
}

bool the_helper_says_whether_the_page_library_loads() {
  // Mutation: drop the `--check-library` branch in the helper's main → it
  // prints its usage and exits 64 for both, so the app can't tell a
  // missing WebKitGTK from a working one.
  auto run = [](const char* library, int* status) {
    const char* argv[] = {OC_WEB_HELPER, "--check-library", library, nullptr};
    gchar* out = nullptr;
    GError* error = nullptr;
    g_spawn_sync(nullptr, const_cast<char**>(argv), nullptr,
                 G_SPAWN_STDERR_TO_DEV_NULL, nullptr, nullptr, &out, nullptr,
                 status, &error);
    if (error) g_error_free(error);
    std::string text = out ? out : "";
    g_free(out);
    return text;
  };
  int status = -1;
  std::string said = run(OC_WEB_LIBRARY, &status);
  CHECK(g_spawn_check_wait_status(status, nullptr),
        "the real library doesn't load: %d, %s", status, said.c_str());
  said = run("/nonexistent/libopencord_web_area_webkit.so", &status);
  CHECK(WIFEXITED(status) && WEXITSTATUS(status) == 3,
        "a missing library isn't exit 3 (%d)", status);
  CHECK(said.find("/nonexistent/libopencord_web_area_webkit.so") !=
            std::string::npos,
        "the reason doesn't name the library: %s", said.c_str());
  return true;
}

bool the_helpers_control_socket_reaches_no_web_process() {
  // Mutation: the helper's control fd keeps no FD_CLOEXEC (neither the
  // helper nor Channel sets it), so WebKit's processes inherit it.
  Remote r;
  CHECK(r.api, "no engine");
  std::string error;
  CHECK(r.Open(64, "plugin-a", &error), "create failed: %s", error.c_str());
  CHECK(r.Loaded(64), "the page didn't load");
  auto helpers = Children(OC_WEB_HELPER);
  CHECK(helpers.size() == 1, "%zu helpers", helpers.size());
  std::map<int, std::string> own = Fds(helpers[0]);
  CHECK(own.count(3) && own.count(4), "the helper has no fd 3 or 4");
  // The helper's own connections: the compositor's and the app's.
  std::set<std::string> private_fds = {own[3], own[4]};
  bool web_process = false;
  for (auto& [pid, comm] : Descendants(helpers[0])) {
    std::map<int, std::string> fds = Fds(pid);
    std::string list;
    for (auto& [fd, what] : fds) list += " " + std::to_string(fd) + "=" + what;
    printf("TEST %d %s:%s\n", pid, comm.c_str(), list.substr(0, 600).c_str());
    if (comm.rfind("WebKitWebProces", 0) == 0) web_process = true;
    for (auto& [fd, what] : fds)
      CHECK(!private_fds.count(what), "%s (%d) holds the helper's %s as fd %d",
            comm.c_str(), pid, what.c_str(), fd);
  }
  CHECK(web_process, "no web process under the helper to look at");
  return true;
}

bool a_helper_flooding_its_own_page_leaves_idle_work_running() {
  // Mutation: the channel reads at G_PRIORITY_DEFAULT and takes every
  // message it has in one dispatch, so idle sources never run.
  Remote r(OC_HOSTILE_HELPER);
  CHECK(r.api, "no engine");
  CHECK(Hostile(r, "flood", 65, "plugin-a"), "no page");
  CHECK(r.h.WaitFor([&] { return r.rec.created[65] == 1; }, kEventMs),
        "the helper didn't start");
  r.h.Pump(200);  // the flood is on
  int idles = 0;
  guint idle = g_idle_add(
      [](gpointer d) -> gboolean {
        (*static_cast<int*>(d))++;
        return G_SOURCE_CONTINUE;
      },
      &idles);
  r.h.Pump(1000);
  g_source_remove(idle);
  printf("TEST idle ran %d times in 1 s of flooding\n", idles);
  CHECK(idles >= 50, "an idle source ran %d times in 1 s", idles);
  CHECK(r.rec.gone[65] == 0, "a helper sending its own page's events was ended");
  return true;
}

bool a_helper_flooding_pages_it_doesnt_have_is_ended() {
  // Mutation: messages for areas a helper doesn't have are dropped
  // without being counted, so 100000 of them never end it.
  Remote r(OC_HOSTILE_HELPER);
  CHECK(r.api, "no engine");
  CHECK(Hostile(r, "polite", 66, "plugin-a"), "no page in area 66");
  CHECK(Hostile(r, "foreign-flood", 67, "plugin-b"), "no page in area 67");
  CHECK(r.h.WaitFor([&] { return r.rec.gone[67] == 1; }, kEventMs),
        "the flooding helper wasn't ended");
  CHECK(!r.rec.failed[67].empty() &&
            r.rec.failed[67][0].find("doesn't have") != std::string::npos,
        "the failure doesn't say why");
  CHECK(r.rec.gone[66] == 0, "plugin-a's page was ended too");
  // Closing pages is not flooding: the events in flight for a page just
  // closed are dropped and its helper goes on with its other page.
  CHECK(Hostile(r, "after-close", 68, "plugin-c"), "no page in area 68");
  CHECK(Hostile(r, "after-close", 69, "plugin-c"), "no page in area 69");
  CHECK(r.h.WaitFor([&] { return r.rec.created[69] == 1; }, kEventMs),
        "plugin-c's second page wasn't made");
  r.Close(68);
  CHECK(r.h.WaitFor(
            [&] { return SawMessage(r.rec, 69, {"after-close-done"}); },
            kEventMs),
        "plugin-c's helper didn't go on after a page closed");
  CHECK(r.rec.gone[69] == 0, "closing a page ended its helper");
  return true;
}

bool a_helper_that_stops_reading_is_ended() {
  // Mutation: the channel never checks that its peer still reads (no
  // stall timer), so a helper that never reads lives on.
  Remote r(OC_HOSTILE_HELPER);
  CHECK(r.api, "no engine");
  OcWeb* web = Hostile(r, "deaf", 70, "plugin-a");
  CHECK(web, "no page");
  CHECK(r.h.WaitFor([&] { return r.rec.created[70] == 1; }, kEventMs),
        "the helper didn't start");
  std::string big = "\"" + std::string(1 << 20, 'p') + "\"";
  r.h.ResetStall();
  int posts = 0;
  for (; posts < 200 && r.rec.gone[70] == 0; posts++) {
    r.api->post(web, big.c_str());
    r.h.Pump(5);
  }
  gint64 posted = g_get_monotonic_time();
  r.h.WaitFor([&] { return r.rec.gone[70] == 1; },
              oc::control::kStallMs + 5000);
  gint64 took = (g_get_monotonic_time() - posted) / 1000;
  printf("TEST %d posts of 1 MiB, ended %lld ms later, main loop blocked "
         "%lld ms at most\n",
         posts, (long long)took, (long long)(r.h.max_gap_us / 1000));
  CHECK(r.rec.gone[70] == 1, "a helper that never reads wasn't ended (%d MiB)",
        posts);
  CHECK(r.h.max_gap_us < 1000000, "the main loop was blocked %lld ms",
        (long long)(r.h.max_gap_us / 1000));
  return true;
}

bool a_helper_that_ignores_sigterm_is_killed_after_two_seconds() {
  // Mutation: Stop sets no timer, so a helper that ignores SIGTERM (and
  // the end of its channel) runs on.
  Remote r(OC_HOSTILE_HELPER);
  CHECK(r.api, "no engine");
  CHECK(Hostile(r, "stubborn", 71, "plugin-a"), "no page");
  CHECK(r.h.WaitFor([&] { return r.rec.created[71] == 1; }, kEventMs),
        "the helper didn't start");
  r.Close(71);  // its last page: SIGTERM
  gint64 closed = g_get_monotonic_time();
  r.h.Pump(1500);
  CHECK(Children(OC_HOSTILE_HELPER).size() == 1,
        "the helper went before SIGKILL was due");
  CHECK(r.h.WaitFor([&] { return Children(OC_HOSTILE_HELPER).empty(); }, 2500),
        "the helper still runs %lld ms after its last page closed",
        (long long)((g_get_monotonic_time() - closed) / 1000));
  return true;
}

bool the_helpers_environment_is_the_apps_without_the_desktops_display() {
  // Mutation: the engine keeps the app's DISPLAY, so the helper could
  // reach an X server.
  Remote r(OC_HOSTILE_HELPER);
  CHECK(r.api, "no engine");
  // As on a real desktop: a display of each kind, and an fd of the app's
  // that isn't close-on-exec.
  g_setenv("DISPLAY", ":77", TRUE);
  g_setenv("WAYLAND_DISPLAY", "wayland-77", TRUE);
  int stray[2];
  CHECK(pipe(stray) == 0, "no pipe");
  OcWeb* web = Hostile(r, "env", 72, "plugin-a");
  g_unsetenv("DISPLAY");
  g_unsetenv("WAYLAND_DISPLAY");
  close(stray[0]);
  close(stray[1]);
  CHECK(web, "no page");
  CHECK(r.h.WaitFor([&] { return SawMessage(r.rec, 72, {"ENV|"}); }, kEventMs),
        "the helper didn't report");
  const std::string env = r.rec.messages[72][0];
  auto value = [&](const std::string& name) {
    size_t at = env.find("|" + name + "=");
    if (at == std::string::npos) return std::string("(missing)");
    at += name.size() + 2;
    return env.substr(at, env.find('|', at) - at);
  };
  const std::string wayland = value("WAYLAND_DISPLAY");
  CHECK(!wayland.empty() && wayland[0] == '/' &&
            !g_file_test(wayland.c_str(), G_FILE_TEST_EXISTS),
        "WAYLAND_DISPLAY is %s", wayland.c_str());
  CHECK(value("DISPLAY") == "(unset)", "DISPLAY is %s",
        value("DISPLAY").c_str());
  CHECK(value("GDK_BACKEND") == "wayland", "GDK_BACKEND is %s",
        value("GDK_BACKEND").c_str());
  CHECK(value("WAYLAND_SOCKET") == "3", "WAYLAND_SOCKET is %s",
        value("WAYLAND_SOCKET").c_str());
  CHECK(value("XDG_RUNTIME_DIR") == g_getenv("XDG_RUNTIME_DIR"),
        "XDG_RUNTIME_DIR is %s", value("XDG_RUNTIME_DIR").c_str());
  const char* bus = g_getenv("DBUS_SESSION_BUS_ADDRESS");
  CHECK(bus && value("DBUS") == bus, "the session bus is %s",
        value("DBUS").c_str());
  CHECK(value("FDS") == "0,1,2,3,4", "the helper's fds are %s",
        value("FDS").c_str());
  return true;
}

bool a_helper_out_of_order_is_ended() {
  // Mutation: no state per page, so a second `created`, an event before
  // `created` and a `create_failed` after it are all taken.
  Remote r(OC_HOSTILE_HELPER);
  CHECK(r.api, "no engine");
  struct Case {
    const char* mode;
    int created;  // `created` hooks it may give
  } cases[] = {{"created-twice", 1},
               {"event-before-created", 0},
               {"failed-after-created", 1}};
  int64_t area = 73;
  for (const Case& c : cases) {
    printf("TEST mode %s\n", c.mode);
    CHECK(Hostile(r, c.mode, area, c.mode), "no page for %s", c.mode);
    CHECK(r.h.WaitFor([&] { return r.rec.gone[area] == 1; }, kEventMs),
          "%s: the page wasn't ended", c.mode);
    CHECK(r.rec.created[area] == c.created, "%s: %d created hooks", c.mode,
          r.rec.created[area]);
    CHECK(r.rec.loaded[area] == 0, "%s: an event got through", c.mode);
    CHECK(!r.rec.failed[area].empty() &&
              r.rec.failed[area][0].find("out of order") != std::string::npos,
          "%s: the failure is %s", c.mode,
          r.rec.failed[area].empty() ? "none" : r.rec.failed[area][0].c_str());
    r.Close(area);
    area++;
  }
  return true;
}

bool a_helpers_reason_is_cut_short() {
  // Mutation: the reason a helper gives is passed on whole (900000 bytes).
  Remote r(OC_HOSTILE_HELPER);
  CHECK(r.api, "no engine");
  CHECK(Hostile(r, "long-why", 76, "plugin-a"), "no page");
  CHECK(r.h.WaitFor([&] { return r.rec.gone[76] == 1; }, kEventMs),
        "the page wasn't ended");
  CHECK(!r.rec.failed[76].empty() && r.rec.failed[76][0].size() <= 512,
        "the reason is %zu bytes",
        r.rec.failed[76].empty() ? 0 : r.rec.failed[76][0].size());
  return true;
}

bool a_fetch_body_at_the_cap_arrives_and_one_over_is_refused() {
  // Mutation: the engine's fetch-body cap is the channel's (bodies over 48
  // MiB don't fit base64 in 64 MiB), so a body at kMaxFetchBody fails.
  Remote r;
  CHECK(r.api, "no engine");
  std::string error;
  OcWeb* web = r.Open(77, "plugin-a", &error);
  CHECK(web, "create failed: %s", error.c_str());
  CHECK(r.Loaded(77), "the page didn't load");
  r.api->post(web, "{\"fetch\":\"cap.bin\"}");
  CHECK(r.h.WaitFor(
            [&] { return SawMessage(r.rec, 77, {"fetched", "cap.bin"}); },
            kStartMs),
        "the body at the cap never arrived");
  char len[64];
  snprintf(len, sizeof(len), "\"len\":%zu", oc::control::kMaxFetchBody);
  CHECK(SawMessage(r.rec, 77, {"cap.bin", "\"status\":200", len}),
        "the body at the cap arrived wrong");
  r.api->post(web, "{\"fetch\":\"over.bin\"}");
  CHECK(r.h.WaitFor(
            [&] { return SawMessage(r.rec, 77, {"fetched", "over.bin"}); },
            kStartMs),
        "the body over the cap got no answer");
  CHECK(SawMessage(r.rec, 77, {"over.bin", "\"error\""}),
        "the body over the cap wasn't refused");
  CHECK(r.rec.gone[77] == 0, "the helper was ended");
  return true;
}

bool a_fetch_body_over_the_cap_is_never_sent_to_the_helper() {
  // Mutation: the engine sends a body over kMaxFetchBody (it fits the
  // channel) and leaves refusing it to the helper.
  Remote r(OC_HOSTILE_HELPER);
  CHECK(r.api, "no engine");
  CHECK(Hostile(r, "fetch-cap", 78, "plugin-a"), "no page");
  CHECK(r.h.WaitFor([&] { return SawMessage(r.rec, 78, {"answered 2 "}); },
                    kStartMs),
        "the helper got no answer for the body over the cap");
  // At the cap: the whole body, as base64 (4/3), went.
  size_t at_cap = oc::control::kMaxFetchBody / 3 * 4;
  bool sent = false, refused = false;
  for (auto& m : r.rec.messages[78]) {
    unsigned long long id = 0, bytes = 0;
    long long status = 0;
    if (sscanf(m.c_str(), "answered %llu status %lld bytes %llu", &id, &status,
               &bytes) != 3)
      continue;
    printf("TEST %s\n", m.c_str());
    if (id == 1) sent = status == 200 && bytes >= at_cap;
    if (id == 2) refused = status == -1 && bytes < 4096;
  }
  CHECK(sent, "the body at the cap didn't go whole");
  CHECK(refused, "the body over the cap went to the helper");
  CHECK(r.rec.gone[78] == 0, "the helper was ended");
  return true;
}

bool a_channel_holds_what_its_peer_cant_take_yet_within_a_bound() {
  // Mutation: a send over the queue's cap ends the channel (as before),
  // so a burst of legitimate big messages kills it.
  int fds[2];
  CHECK(socketpair(AF_UNIX, SOCK_STREAM | SOCK_CLOEXEC, 0, fds) == 0,
        "no socketpair");
  struct State {
    bool closed = false;
    std::string why;
  } state;
  oc::control::Channel::Handlers handlers;
  handlers.data = &state;
  handlers.closed = [](void* d, const std::string& why) {
    static_cast<State*>(d)->closed = true;
    static_cast<State*>(d)->why = why;
  };
  oc::control::ChannelLimits limits;
  limits.max_send_message = oc::control::kMaxAppMessage;
  limits.stall_ms = 1000;
  auto channel = std::make_unique<oc::control::Channel>(fds[0], handlers, limits);
  Json big = Json::Object();
  big.set("name", Json::String("post"));
  big.set("json", Json::String(std::string(size_t{8} << 20, 'b')));
  int taken = 0, refused = 0;
  for (int i = 0; i < 80; i++) (channel->Send(big) ? taken : refused)++;
  printf("TEST %d of 8 MiB queued, %d refused, %zu MiB waiting\n", taken,
         refused, channel->queued() >> 20);
  CHECK(!state.closed, "a full queue ended the channel: %s", state.why.c_str());
  CHECK(taken >= 40, "only %d of 8 MiB queued", taken);
  CHECK(refused > 0, "nothing was refused: the queue has no cap");
  CHECK(channel->queued() <= oc::control::kMaxQueue,
        "%zu MiB waiting", channel->queued() >> 20);
  // Small messages (an answer saying "refused") still go, within a bound.
  Json small = Json::Object();
  small.set("name", Json::String("answer"));
  small.set("json", Json::String(std::string(32 << 10, 's')));
  int smalls = 0;
  while (smalls < 100000 && channel->Send(small)) smalls++;
  printf("TEST then %d small ones, %zu MiB waiting\n", smalls,
         channel->queued() >> 20);
  CHECK(channel->queued() > oc::control::kMaxQueue,
        "small messages weren't let past the cap (%d)", smalls);
  CHECK(channel->queued() <= oc::control::kMaxQueue + oc::control::kSmallReserve,
        "small messages have no bound (%zu MiB)", channel->queued() >> 20);
  CHECK(!state.closed, "a full queue ended the channel: %s", state.why.c_str());
  // A peer that reads, slowly: what was queued keeps it alive.
  char buf[1 << 16];
  gint64 until = g_get_monotonic_time() + 1500 * 1000;
  while (g_get_monotonic_time() < until && !state.closed) {
    for (int i = 0; i < 16; i++) (void)!recv(fds[1], buf, sizeof(buf), MSG_DONTWAIT);
    g_main_context_iteration(nullptr, FALSE);
    g_usleep(2000);
  }
  CHECK(!state.closed, "a peer reading slowly was taken for one that stopped");
  // A peer that stops reading: ended once nothing moves for stall_ms.
  until = g_get_monotonic_time() + 3000 * 1000;
  while (g_get_monotonic_time() < until && !state.closed) {
    g_main_context_iteration(nullptr, FALSE);
    g_usleep(2000);
  }
  CHECK(state.closed && state.why.find("without taking any") != std::string::npos,
        "a peer that stopped reading wasn't left for it (%s)", state.why.c_str());
  channel.reset();
  close(fds[1]);
  return true;
}

bool big_fetch_answers_at_once_all_reach_a_slow_helper() {
  // Mutation: the queue's cap back at 128 MiB, ending the channel: two
  // answers at the cap and six of 20 MiB kill the helper.
  Remote r(OC_HOSTILE_HELPER);
  CHECK(r.api, "no engine");
  CHECK(Hostile(r, "fetch-many", 79, "plugin-a"), "no page");
  auto answered = [&](int want, int* ok) {
    int n = 0;
    *ok = 0;
    for (auto& m : r.rec.messages[79]) {
      unsigned long long id = 0, bytes = 0;
      long long status = 0;
      if (sscanf(m.c_str(), "answered %llu status %lld bytes %llu", &id,
                 &status, &bytes) != 3)
        continue;
      n++;
      size_t body = id <= 2 ? oc::control::kMaxFetchBody : size_t{20} << 20;
      if (status == 200 && bytes >= body / 3 * 4) (*ok)++;
    }
    return n >= want;
  };
  int ok = 0;
  r.h.WaitFor([&] { return answered(8, &ok) || r.rec.gone[79] != 0; }, 60000);
  printf("TEST %d of 8 answers arrived whole\n", ok);
  CHECK(r.rec.gone[79] == 0, "the helper was ended: %s",
        r.rec.failed[79].empty() ? "?" : r.rec.failed[79][0].c_str());
  CHECK(ok == 8, "%d of 8 answers arrived whole", ok);
  return true;
}

bool fetch_answers_past_the_bound_fail_alone() {
  // Mutation: a send over the queue's cap ends the channel, so six answers
  // at the cap (512 MiB as base64) kill the helper and its pages.
  Remote r(OC_HOSTILE_HELPER);
  CHECK(r.api, "no engine");
  CHECK(Hostile(r, "fetch-six-cap", 80, "plugin-a"), "no page");
  int whole = 0, refused = 0, n = 0;
  r.h.WaitFor(
      [&] {
        whole = refused = n = 0;
        for (auto& m : r.rec.messages[80]) {
          unsigned long long id = 0, bytes = 0;
          long long status = 0;
          if (sscanf(m.c_str(), "answered %llu status %lld bytes %llu", &id,
                     &status, &bytes) != 3)
            continue;
          n++;
          if (status == 200 && bytes >= oc::control::kMaxFetchBody / 3 * 4)
            whole++;
          if (status == -1) refused++;
        }
        return n == 6 || r.rec.gone[80] != 0;
      },
      60000);
  printf("TEST six answers at the cap: %d whole, %d refused\n", whole, refused);
  CHECK(r.rec.gone[80] == 0, "the helper was ended: %s",
        r.rec.failed[80].empty() ? "?" : r.rec.failed[80][0].c_str());
  CHECK(n == 6 && whole + refused == 6, "%d answers (%d whole, %d refused)", n,
        whole, refused);
  CHECK(whole >= 4, "only %d whole", whole);
  return true;
}

bool a_helpers_message_name_is_cut_short() {
  // Mutation: the name a helper gives a bad message reaches the log and
  // the failure whole (900000 bytes).
  for (const char* mode : {"long-name", "long-name-no-area"}) {
    Remote r(OC_HOSTILE_HELPER);
    CHECK(r.api, "no engine");
    CHECK(Hostile(r, mode, 81, "plugin-a"), "%s: no page", mode);
    CHECK(r.h.WaitFor([&] { return r.rec.gone[81] == 1; }, kEventMs),
          "%s: the page wasn't ended", mode);
    CHECK(!r.rec.failed[81].empty() && r.rec.failed[81][0].size() <= 512,
          "%s: the failure is %zu bytes", mode,
          r.rec.failed[81].empty() ? 0 : r.rec.failed[81][0].size());
  }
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
    TEST(a_directory_is_released_only_once_its_helper_has_exited),
    TEST(the_helper_says_whether_the_page_library_loads),
    TEST(a_helper_ended_by_a_signal_says_which),
    TEST(the_helpers_control_socket_reaches_no_web_process),
    TEST(a_helper_flooding_its_own_page_leaves_idle_work_running),
    TEST(a_helper_flooding_pages_it_doesnt_have_is_ended),
    TEST(a_helper_that_stops_reading_is_ended),
    TEST(a_helper_that_ignores_sigterm_is_killed_after_two_seconds),
    TEST(the_helpers_environment_is_the_apps_without_the_desktops_display),
    TEST(a_helper_out_of_order_is_ended),
    TEST(a_helpers_reason_is_cut_short),
    TEST(a_fetch_body_at_the_cap_arrives_and_one_over_is_refused),
    TEST(a_fetch_body_over_the_cap_is_never_sent_to_the_helper),
    TEST(a_channel_holds_what_its_peer_cant_take_yet_within_a_bound),
    TEST(big_fetch_answers_at_once_all_reach_a_slow_helper),
    TEST(fetch_answers_past_the_bound_fail_alone),
    TEST(a_helpers_message_name_is_cut_short),
};

}  // namespace

const std::vector<Test>& RemoteTests() {
  return kRemoteTests;
}

}  // namespace octest
