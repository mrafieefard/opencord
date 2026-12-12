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
//
// usage: oc_hostile_helper --control-fd N --library PATH
#include <errno.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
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
  char buf[512];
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

static void misbehave(const char* mode, long long area) {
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
  send_text("{\"name\":\"ready\"}");
  int done = 0;
  for (;;) {
    unsigned char h[4];
    if (!read_all(h, 4)) return 0;  // the app closed the channel
    uint32_t header = h[0] | h[1] << 8 | h[2] << 16 | (uint32_t)h[3] << 24;
    size_t length = header & 0x7fffffffu;
    char* body = malloc(length + 1);
    if (!body || !read_all(body, length)) return 0;
    body[length] = 0;
    const char* area_at = strstr(body, "\"area\":");
    if (!done && strstr(body, "\"name\":\"create\"") && area_at) {
      long long area = atoll(area_at + 7);
      sendf("{\"name\":\"created\",\"area\":%lld%s}", area, NULL);
      misbehave(mode, area);
      done = 1;
    }
    free(body);
  }
}
