// The remote engine tests' hostile helper: speaks the control channel as a
// helper whose web content has taken it over. It answers the first
// `create` with `created`, then does what OC_HOSTILE_MODE says:
//
//   polite           loaded, and a message {"polite":true}
//   oversize         one well-formed frame of 2 MiB (a message event)
//   garbage          a frame that isn't JSON
//   deep             an array nested 500000 deep, in one frame
//   bad-types        {"name":"loaded","area":"sixty"}
//   too-many-pieces  65 pieces of 1 MiB, every one saying more follow
//   nul-in-string    a message whose json holds \u0000
//   many-values      a message with 70000 values in it
//   foreign          loaded and a message for its area - 1 (not its own),
//                    then a message "foreign-done" for its own
//   foreign-flood    100000 focus events for its area - 1
//   flood            focus events for its own area, as fast as it can, for
//                    ever
//   deaf             never reads its channel again
//   stubborn         ignores SIGTERM and the end of its channel
//   env              a message with its environment and open fds
//   created-twice    created again
//   event-before-created  loaded, with no created first
//   failed-after-created  create_failed after created
//   long-why         create_failed with a reason of 900000 bytes
//   after-close      makes every page it is asked for; when one is
//                    destroyed, 200 focus events for it (in flight, as a
//                    page closing has), then a message "after-close-done"
//                    for another
//   fetch-cap        fetches cap.bin and over.bin; for each answer, a
//                    message "answered <id> status <s> bytes <n>" (n: the
//                    answer's size on the channel, every piece)
//   fetch-many       the same for 2 cap.bin and 6 mid.bin (20 MiB)
//   fetch-six-cap    the same for 6 cap.bin
//                    (the fetch modes read slowly: 5 ms a frame)
//   long-name        a message for its page named with 900000 bytes
//   long-name-no-area  the same, with no area
//   exit-after-created  exits with 7, 200 ms after `created` (before any
//                    frame: it draws none)
//   trap-after-created  killed by SIGTRAP 200 ms after `created`, as
//                    g_error() ends a process
//                    (WebKitGTK's, when its sandbox can't start)
//   trap-before-created  the same, on its first `create`, unanswered
//   gone-again-and-again  50 times process_gone for its page, then a message
//                    whose name holds control characters and a line that looks
//                    like the log's own
//
// usage: oc_hostile_helper --control-fd N --library PATH
#include <dirent.h>
#include <errno.h>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/resource.h>
#include <sys/socket.h>
#include <unistd.h>

static int control = -1;

static void send_frame(const char* body, size_t length, int more) {
  uint32_t header = (uint32_t)length | (more ? 0x80000000u : 0);
  unsigned char h[4] = {header & 0xff, (header >> 8) & 0xff,
                        (header >> 16) & 0xff, (header >> 24) & 0xff};
  if (send(control, h, 4, MSG_NOSIGNAL) != 4) exit(3);
  size_t sent = 0;
  while (sent < length) {
    ssize_t n = send(control, body + sent, length - sent, MSG_NOSIGNAL);
    if (n <= 0) {
      if (n < 0 && errno == EINTR) continue;
      exit(3);  // the app ended the channel
    }
    sent += (size_t)n;
  }
}

static void send_text(const char* text) {
  send_frame(text, strlen(text), 0);
}

static void sendf(const char* format, long long area, const char* extra) {
  char buf[8192];
  snprintf(buf, sizeof(buf), format, area, extra ? extra : "");
  send_text(buf);
}

static int read_all(void* into, size_t length) {
  size_t got = 0;
  while (got < length) {
    ssize_t n = read(control, (char*)into + got, length - got);
    if (n <= 0) {
      if (n < 0 && errno == EINTR) continue;
      return 0;
    }
    got += (size_t)n;
  }
  return 1;
}

// `value` without the characters JSON would need escaped.
static void add(char* out, size_t size, const char* name, const char* value) {
  size_t at = strlen(out);
  snprintf(out + at, size - at, "|%s=%s", name, value ? value : "(unset)");
  for (char* c = out + at; *c; c++)
    if (*c == '"' || *c == '\\' || (unsigned char)*c < 0x20) *c = '_';
}

static void report_environment(long long area) {
  char text[4096] = "ENV";
  add(text, sizeof(text), "WAYLAND_DISPLAY", getenv("WAYLAND_DISPLAY"));
  add(text, sizeof(text), "DISPLAY", getenv("DISPLAY"));
  add(text, sizeof(text), "GDK_BACKEND", getenv("GDK_BACKEND"));
  add(text, sizeof(text), "XDG_RUNTIME_DIR", getenv("XDG_RUNTIME_DIR"));
  add(text, sizeof(text), "DBUS", getenv("DBUS_SESSION_BUS_ADDRESS"));
  add(text, sizeof(text), "WAYLAND_SOCKET", getenv("WAYLAND_SOCKET"));
  char fds[1024] = "";
  DIR* dir = opendir("/proc/self/fd");
  int listed = dirfd(dir);
  int seen[256], n = 0;
  struct dirent* e;
  while ((e = readdir(dir)) && n < 256) {
    if (e->d_name[0] == '.') continue;
    int fd = atoi(e->d_name);
    if (fd != listed) seen[n++] = fd;
  }
  closedir(dir);
  for (int i = 0; i < n; i++)  // sorted, small
    for (int j = i + 1; j < n; j++)
      if (seen[j] < seen[i]) {
        int t = seen[i];
        seen[i] = seen[j];
        seen[j] = t;
      }
  for (int i = 0; i < n; i++) {
    size_t at = strlen(fds);
    snprintf(fds + at, sizeof(fds) - at, i ? ",%d" : "%d", seen[i]);
  }
  add(text, sizeof(text), "FDS", fds);
  sendf("{\"name\":\"message\",\"area\":%lld,\"json\":\"%s\","
        "\"since_press_ms\":-1}",
        area, text);
}

static void fetch(long long area, int id, const char* path) {
  char buf[512];
  snprintf(buf, sizeof(buf),
           "{\"name\":\"fetch\",\"area\":%lld,\"id\":%d,\"url\":"
           "\"opencord-plugin://test/%s\",\"range\":null,\"media\":false}",
           area, id, path);
  send_text(buf);
}

static void long_name(long long area, int with_area) {
  size_t n = 900000;
  char* body = malloc(n + 128);
  size_t at = (size_t)sprintf(body, "{\"name\":\"");
  memset(body + at, 'n', n);
  at += n;
  if (with_area)
    at += (size_t)sprintf(body + at, "\",\"area\":%lld}", area);
  else
    at += (size_t)sprintf(body + at, "\"}");
  send_frame(body, at, 0);
  free(body);
}

// Ends the process as g_error() does: SIGTRAP, without a core dump. The
// limit is 1, as the real helper's: 0 doesn't stop a dump piped to a program
// (oc_web_helper.cc, LimitCoreDumps).
static void trap(void) {
  struct rlimit core;
  if (getrlimit(RLIMIT_CORE, &core) == 0 && core.rlim_max != 0) {
    core.rlim_cur = 1;
    setrlimit(RLIMIT_CORE, &core);
  }
  signal(SIGTRAP, SIG_DFL);
  raise(SIGTRAP);
  _exit(70);  // not reached
}

static void misbehave(const char* mode, long long area) {
  // The two after `created`: a moment later, so the app has read it.
  if (strcmp(mode, "exit-after-created") == 0) {
    usleep(200 * 1000);
    exit(7);
  }
  if (strcmp(mode, "trap-after-created") == 0) {
    usleep(200 * 1000);
    trap();
  }
  if (strcmp(mode, "gone-again-and-again") == 0) {
    for (int i = 0; i < 50; i++)
      sendf("{\"name\":\"process_gone\",\"area\":%lld%s}", area, NULL);
    sendf("{\"name\":\"x\\r\\n\\u001b[31mACTION forged\",\"area\":%lld%s}",
          area, NULL);
    return;
  }
  if (strcmp(mode, "fetch-cap") == 0) {
    fetch(area, 1, "cap.bin");
    fetch(area, 2, "over.bin");
    return;
  }
  if (strcmp(mode, "fetch-many") == 0) {
    for (int i = 1; i <= 2; i++) fetch(area, i, "cap.bin");
    for (int i = 3; i <= 8; i++) fetch(area, i, "mid.bin");
    return;
  }
  if (strcmp(mode, "fetch-six-cap") == 0) {
    for (int i = 1; i <= 6; i++) fetch(area, i, "cap.bin");
    return;
  }
  if (strcmp(mode, "long-name") == 0 || strcmp(mode, "long-name-no-area") == 0) {
    long_name(area, strcmp(mode, "long-name") == 0);
    return;
  }
  if (strcmp(mode, "polite") == 0) {
    sendf("{\"name\":\"loaded\",\"area\":%lld%s}", area, NULL);
    sendf("{\"name\":\"message\",\"area\":%lld,\"json\":\"{\\\"polite\\\":true}"
          "\",\"since_press_ms\":-1%s}",
          area, NULL);
  } else if (strcmp(mode, "oversize") == 0) {
    const size_t size = 2u << 20;
    char* body = malloc(size + 1);
    int head = snprintf(body, size, "{\"name\":\"message\",\"area\":%lld,"
                        "\"since_press_ms\":-1,\"json\":\"", area);
    memset(body + head, 'x', size - head - 2);
    memcpy(body + size - 2, "\"}", 2);
    send_frame(body, size, 0);
    free(body);
  } else if (strcmp(mode, "garbage") == 0) {
    send_text("this is not json {{{");
  } else if (strcmp(mode, "deep") == 0) {
    const size_t n = 500000;
    char* body = malloc(2 * n);
    memset(body, '[', n);
    memset(body + n, ']', n);
    send_frame(body, 2 * n, 0);
    free(body);
  } else if (strcmp(mode, "bad-types") == 0) {
    send_text("{\"name\":\"loaded\",\"area\":\"sixty\"}");
  } else if (strcmp(mode, "too-many-pieces") == 0) {
    const size_t piece = 1u << 20;
    char* body = malloc(piece);
    memset(body, ' ', piece);
    for (int i = 0; i < 65; i++) send_frame(body, piece, 1);
    free(body);
  } else if (strcmp(mode, "nul-in-string") == 0) {
    sendf("{\"name\":\"message\",\"area\":%lld,\"json\":\"a\\u0000b\","
          "\"since_press_ms\":-1%s}",
          area, NULL);
  } else if (strcmp(mode, "many-values") == 0) {
    const int n = 70000;
    char* body = malloc(64 + 2 * n + 64);
    int at = sprintf(body, "{\"name\":\"message\",\"area\":%lld,\"json\":\"x\","
                     "\"since_press_ms\":-1,\"pad\":[", area);
    for (int i = 0; i < n; i++) {
      body[at++] = '0';
      body[at++] = i + 1 < n ? ',' : ']';
    }
    body[at++] = '}';
    send_frame(body, at, 0);
    free(body);
  } else if (strcmp(mode, "foreign-flood") == 0) {
    for (int i = 0; i < 100000; i++)
      sendf("{\"name\":\"focus\",\"area\":%lld,\"focused\":true%s}",
            area - 1, NULL);
  } else if (strcmp(mode, "flood") == 0) {
    for (;;)
      sendf("{\"name\":\"focus\",\"area\":%lld,\"focused\":true%s}",
            area, NULL);
  } else if (strcmp(mode, "deaf") == 0) {
    for (;;) pause();
  } else if (strcmp(mode, "env") == 0) {
    report_environment(area);
  } else if (strcmp(mode, "created-twice") == 0) {
    sendf("{\"name\":\"created\",\"area\":%lld%s}", area, NULL);
  } else if (strcmp(mode, "event-before-created") == 0) {
    sendf("{\"name\":\"loaded\",\"area\":%lld%s}", area, NULL);
  } else if (strcmp(mode, "failed-after-created") == 0) {
    sendf("{\"name\":\"create_failed\",\"area\":%lld,\"why\":\"late\"%s}",
          area, NULL);
  } else if (strcmp(mode, "long-why") == 0) {
    const size_t n = 900000;
    char* body = malloc(n + 128);
    int at = sprintf(body, "{\"name\":\"create_failed\",\"area\":%lld,"
                     "\"why\":\"", area);
    memset(body + at, 'w', n);
    at += n;
    at += sprintf(body + at, "\"}");
    send_frame(body, at, 0);
    free(body);
  } else if (strcmp(mode, "foreign") == 0) {
    sendf("{\"name\":\"loaded\",\"area\":%lld%s}", area - 1, NULL);
    sendf("{\"name\":\"message\",\"area\":%lld,\"json\":\"{\\\"foreign\\\":1}"
          "\",\"since_press_ms\":-1%s}",
          area - 1, NULL);
    sendf("{\"name\":\"message\",\"area\":%lld,\"json\":\"{\\\"foreign-done\\\""
          ":1}\",\"since_press_ms\":-1%s}",
          area, NULL);
  }
}

int main(int argc, char** argv) {
  for (int i = 1; i + 1 < argc; i++)
    if (strcmp(argv[i], "--control-fd") == 0) control = atoi(argv[i + 1]);
  if (control < 0) return 64;
  const char* mode = getenv("OC_HOSTILE_MODE");
  if (!mode) mode = "polite";
  const int stubborn = strcmp(mode, "stubborn") == 0;
  if (stubborn) signal(SIGTERM, SIG_IGN);
  // Modes that are a message in place of `created`.
  const int no_created = strcmp(mode, "event-before-created") == 0 ||
                         strcmp(mode, "long-why") == 0;
  send_text("{\"name\":\"ready\"}");
  int done = 0;
  const int fetch_cap = strncmp(mode, "fetch-", 6) == 0;
  long long answer_id = 0, answer_status = 0, answer_area = 0;
  size_t answer_bytes = 0;
  int in_answer = 0;
  long long areas[16];
  int n_areas = 0;
  for (;;) {
    unsigned char h[4];
    if (!read_all(h, 4)) {  // the app closed the channel
      if (!stubborn) return 0;
      for (;;) pause();
    }
    uint32_t header = h[0] | h[1] << 8 | h[2] << 16 | (uint32_t)h[3] << 24;
    size_t length = header & 0x7fffffffu;
    char* body = malloc(length + 1);
    if (!body || !read_all(body, length)) return 0;
    body[length] = 0;
    int more = (header & 0x80000000u) != 0;
    if (fetch_cap) usleep(5000);  // a helper that reads slowly
    if (fetch_cap && (in_answer || strstr(body, "\"name\":\"answer_fetch\""))) {
      if (!in_answer) {
        const char* id = strstr(body, "\"id\":");
        const char* status = strstr(body, "\"status\":");
        const char* at = strstr(body, "\"area\":");
        answer_id = id ? atoll(id + 5) : 0;
        answer_status = status ? atoll(status + 9) : 0;
        answer_area = at ? atoll(at + 7) : 0;
        answer_bytes = 0;
        in_answer = 1;
      }
      answer_bytes += length;
      if (!more) {
        char text[128];
        snprintf(text, sizeof(text), "answered %lld status %lld bytes %zu",
                 answer_id, answer_status, answer_bytes);
        sendf("{\"name\":\"message\",\"area\":%lld,\"json\":\"%s\","
              "\"since_press_ms\":-1}",
              answer_area, text);
        in_answer = 0;
      }
      free(body);
      continue;
    }
    const char* area_at = strstr(body, "\"area\":");
    const int after_close = strcmp(mode, "after-close") == 0;
    if (area_at && strstr(body, "\"name\":\"create\"") &&
        (!done || after_close)) {
      long long area = atoll(area_at + 7);
      if (n_areas < 16) areas[n_areas++] = area;
      if (strcmp(mode, "trap-before-created") == 0) trap();
      if (!no_created)
        sendf("{\"name\":\"created\",\"area\":%lld%s}", area, NULL);
      if (!done) misbehave(mode, area);
      done = 1;
    } else if (area_at && after_close && strstr(body, "\"name\":\"destroy\"")) {
      long long gone = atoll(area_at + 7);
      for (int i = 0; i < 200; i++)
        sendf("{\"name\":\"focus\",\"area\":%lld,\"focused\":true%s}",
              gone, NULL);
      for (int i = 0; i < n_areas; i++)
        if (areas[i] != gone)
          sendf("{\"name\":\"message\",\"area\":%lld,\"json\":"
                "\"{\\\"after-close-done\\\":1}\",\"since_press_ms\":-1%s}",
                areas[i], NULL);
    }
    free(body);
  }
}
