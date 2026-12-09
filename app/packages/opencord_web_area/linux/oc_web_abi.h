// The C ABI between the Flutter plugin and the WebKitGTK library (web apps
// plan Task 5). The plugin never links WebKitGTK: it loads
// libopencord_web_area_webkit.so on first use and asks it for this table,
// so the app starts, and areas report `webkit_missing`, where WebKitGTK
// isn't installed.
//
// Everything runs on the GTK main thread.

#ifndef OC_WEB_ABI_H_
#define OC_WEB_ABI_H_

#include <gtk/gtk.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

#define OC_WEB_ABI_VERSION 7

typedef struct OcWeb OcWeb;

// What a view tells the plugin. `since_press_ms` is -1 when the view has
// never been pressed. Ids are answered with the table's `answer_*`.
typedef struct {
  // `range`: the request's `Range` header, or null. `media`: a media
  // element asks.
  void (*fetch)(void* ctx, int64_t area, uint64_t id, const char* url,
                const char* range, int media);
  void (*loaded)(void* ctx, int64_t area);
  void (*load_failed)(void* ctx, int64_t area, const char* message);
  void (*process_gone)(void* ctx, int64_t area);
  void (*navigation_blocked)(void* ctx, int64_t area, const char* url);
  void (*open_link)(void* ctx, int64_t area, const char* url,
                    int64_t since_press_ms);
  void (*message)(void* ctx, int64_t area, const char* json,
                  int64_t since_press_ms);
  // `default_text` is null but for a prompt.
  void (*dialog)(void* ctx, int64_t area, uint64_t id, const char* kind,
                 const char* message, const char* default_text);
  void (*choose_files)(void* ctx, int64_t area, uint64_t id,
                       const char* const* accept, int n_accept, int multiple);
  void (*focus)(void* ctx, int64_t area, int focused);
  void (*shortcut)(void* ctx, int64_t area, int index);
} OcWebEvents;

// A key combination the app keeps: `key` is Flutter's logical key id.
typedef struct {
  int64_t key;
  int control;
  int shift;
  int alt;
  int meta;
} OcWebShortcut;

// `bgra` is null when there's no picture. Otherwise it's `height` rows of
// `stride` bytes, each pixel 4 bytes, blue first and alpha premultiplied
// (cairo's ARGB32 on a little-endian machine), at the screen's scale, and
// valid only during the call.
typedef void (*OcWebSnapshotDone)(void* user, const uint8_t* bgra, int width,
                                  int height, int stride);

// A note of the page: `state` is WebKit's session state, serialized
// (`state_length` bytes) once the script has answered or its time is up,
// `url` the page's address, and `page` the note script's JSON,
// `{"sx", "sy", "session"}`. Each is null when there's none, and valid
// only during the call.
typedef void (*OcWebNoteDone)(void* user, const uint8_t* state,
                              size_t state_length, const char* url,
                              const char* page);

typedef struct {
  int version;
  // Null with `*error` set (g_free it) when the view can't be made.
  // `restore_state` (`restore_length` bytes, or null) is a note's `state`
  // to load the page from; one whose page isn't under `origin` loads
  // `entry_url`.
  OcWeb* (*create)(GtkWidget* overlay, int64_t area, const char* storage_dir,
                   const char* origin, const char* entry_url,
                   const char* init_script, int dev_tools,
                   const uint8_t* restore_state, size_t restore_length,
                   const OcWebEvents* events, void* ctx, char** error);
  // The view is laid out at the frame and shows only the part inside the
  // clip (both in the overlay's coordinates). `top_radius` and
  // `bottom_radius` round the frame's corners. A view that isn't `interactive` shows its page
  // and takes no pointer or keyboard input.
  void (*set_frame)(OcWeb* web, double x, double y, double width,
                    double height, double clip_x, double clip_y,
                    double clip_width, double clip_height, int visible,
                    double top_radius, double bottom_radius,
                    int interactive);
  void (*post)(OcWeb* web, const char* json);
  void (*reload)(OcWeb* web);
  void (*focus)(OcWeb* web);
  // `done` is called exactly once, also when the view goes first.
  void (*snapshot)(OcWeb* web, OcWebSnapshotDone done, void* user);
  // `script` is an async function's body, run with `wait` (`wait_ms`) in
  // the "opencord" world, which no page script reaches; the string it
  // gives is the note's `page`. The note comes without it `wait_ms` + 100
  // ms in (a page paused by its own dialog runs no script). `done` is
  // called exactly once, also when the view goes first.
  void (*take_note)(OcWeb* web, const char* script, int wait_ms,
                    OcWebNoteDone done, void* user);
  void (*set_shortcuts)(OcWeb* web, const OcWebShortcut* list, int n);
  // `status` < 0 ends the request with an error. Exactly one of `body` and
  // `file_path` is used: a file is streamed from disk. `file_offset` >= 0
  // sends only `file_length` bytes from there (a piece, at most 8 MB).
  void (*answer_fetch)(OcWeb* web, uint64_t id, int status,
                       const char* const* names, const char* const* values,
                       int n_headers, const uint8_t* body, size_t length,
                       const char* file_path, int64_t file_offset,
                       int64_t file_length);
  void (*answer_dialog)(OcWeb* web, uint64_t id, int ok, const char* text);
  void (*answer_files)(OcWeb* web, uint64_t id, const char* const* paths,
                       int n);
  // Ends the view; everything it still waits for is answered or dropped.
  void (*destroy)(OcWeb* web);
} OcWebApi;

typedef const OcWebApi* (*OcWebApiFn)(void);

// The library's one export.
const OcWebApi* oc_web_api(void);

#ifdef __cplusplus
}
#endif

#endif  // OC_WEB_ABI_H_
