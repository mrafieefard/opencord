// The control channel between the app and a page helper (Linux compositor
// pages plan, Task 3): length-framed JSON over a socketpair.
//
// A frame is a 4-byte little-endian header and a body. The header's low 31
// bits are the body's length, at most kMaxFrame (1 MiB); its top bit says
// more pieces of the same message follow. A message is the bodies of its
// pieces put together (at most kMaxMessage), and is one JSON object with a
// "name" (the OcWebApi call or OcWebEvents callback it stands for, with the
// same arguments) and its fields. Bytes travel as base64 strings.
//
// The helper holds web content, so the app treats everything it sends as
// hostile: a frame over the cap, a message over its total, JSON that isn't
// well formed (or nests deeper than kMaxDepth, or has more than kMaxValues
// values, or strings that aren't UTF-8 or hold NUL) ends the channel, and
// with it the helper. Nothing it sends allocates more than the message cap
// allows, and nothing blocks: the fd is non-blocking, reads are bounded per
// wake-up, and writes wait in a queue of at most kMaxQueue bytes (a peer that
// stops reading past that ends the channel too).
//
// Everything runs on the GLib main context that was the thread's default
// when the channel was made. No GTK types: the app and the helper both use
// it.
#pragma once

#include <glib.h>
#include <stddef.h>
#include <stdint.h>

#include <deque>
#include <memory>
#include <string>
#include <utility>
#include <vector>

namespace oc {
namespace control {

constexpr size_t kMaxFrame = size_t{1} << 20;     // one frame's body
constexpr size_t kMaxMessage = size_t{64} << 20;  // one message, all pieces
// Bytes waiting to be sent: four fetch answers at kMaxFetchBody. Past it a
// big message is refused (the channel goes on), and a small one (an
// answer saying "refused", a frame) still goes, within kSmallReserve more.
constexpr size_t kMaxQueue = size_t{384} << 20;
constexpr size_t kSmallMessage = size_t{64} << 10;
constexpr size_t kSmallReserve = size_t{16} << 20;
// Bytes fields, before base64. A fetch body from the app: the biggest
// answer the app gives a page whole (webAreaWholeFileBytes in
// lib/src/ranges.dart), so the helper's reader takes messages of
// kMaxAppMessage. What the helper sends back (a snapshot, a note's state):
// within the app's kMaxMessage once base64 has made it 4/3 bigger.
constexpr size_t kMaxFetchBody = size_t{64} << 20;
constexpr size_t kMaxAppMessage = size_t{96} << 20;
constexpr size_t kMaxReplyBytes = size_t{40} << 20;
// No bytes written for this long while some wait: the peer stopped reading.
constexpr guint kStallMs = 15000;
constexpr int kMaxDepth = 16;                     // nested arrays and objects
constexpr size_t kMaxValues = 65536;              // values in one message
// Read in one wake-up, so a peer that floods can't hold the loop.
constexpr size_t kReadPerWakeup = size_t{1} << 20;
// Messages handled in one dispatch; the rest wait for the next turn of the
// loop. Reading runs at G_PRIORITY_DEFAULT_IDLE, below GTK's redraws, so a
// peer that floods leaves the app's own work (idle work too) running.
constexpr size_t kMessagesPerDispatch = 64;
constexpr int kReadPriority = G_PRIORITY_DEFAULT_IDLE;

// A JSON value. Numbers keep an int64 when they were written as integers.
class Json {
 public:
  enum class Type { Null, Bool, Int, Double, String, Array, Object };

  Json() = default;
  static Json Bool(bool b);
  static Json Int(int64_t i);
  static Json Double(double d);
  static Json String(std::string s);
  static Json Array();
  static Json Object();
  // Null for a null pointer.
  static Json StringOrNull(const char* s);
  // A base64 string of the bytes, or null for a null pointer.
  static Json Bytes(const uint8_t* data, size_t length);

  Type type() const { return type_; }
  bool is_null() const { return type_ == Type::Null; }

  // Builders (on an Object / an Array).
  Json& set(const std::string& key, Json value);
  Json& push(Json value);

  // Readers: null when the key is missing or the value has another type.
  const Json* get(const std::string& key) const;
  const std::vector<Json>& items() const { return array_; }
  const std::vector<std::pair<std::string, Json>>& members() const {
    return object_;
  }
  bool as_bool() const { return bool_; }
  int64_t as_int() const { return int_; }
  double as_double() const {
    return type_ == Type::Int ? static_cast<double>(int_) : double_;
  }
  const std::string& as_string() const { return string_; }

 private:
  Type type_ = Type::Null;
  bool bool_ = false;
  int64_t int_ = 0;
  double double_ = 0;
  std::string string_;
  std::vector<Json> array_;
  std::vector<std::pair<std::string, Json>> object_;
};

// Writes `value` as JSON. Strings that aren't valid UTF-8 are made valid
// (a page's odd text never makes a message the other side refuses).
std::string Encode(const Json& value);

// Parses one JSON document with the limits above; false with `*why`.
bool Parse(const char* text, size_t length, Json* out, std::string* why);

// Typed field readers for a message: false when the field is missing or of
// another type (or, for ints, out of [min, max]).
bool GetInt(const Json& m, const char* key, int64_t min, int64_t max,
            int64_t* out);
bool GetString(const Json& m, const char* key, const std::string** out);
// A string, or null: `*out` is null for null.
bool GetStringOrNull(const Json& m, const char* key, const std::string** out);
bool GetBool(const Json& m, const char* key, bool* out);
bool GetNumber(const Json& m, const char* key, double* out);
// Base64 bytes, or null (`*present` false). At most `max` bytes decoded.
bool GetBytes(const Json& m, const char* key, size_t max,
              std::vector<uint8_t>* out, bool* present);
// A list of at most `max` strings.
bool GetStrings(const Json& m, const char* key, size_t max,
                std::vector<std::string>* out);

struct ChannelLimits {
  size_t max_frame = kMaxFrame;
  size_t max_message = kMaxMessage;       // one message read
  size_t max_send_message = kMaxMessage;  // one message sent
  size_t max_queue = kMaxQueue;
  guint stall_ms = kStallMs;
};

class Channel {
 public:
  struct Handlers {
    void* data = nullptr;
    // A whole message. It may destroy the channel.
    void (*message)(void* data, const Json& message) = nullptr;
    // The channel ended: the peer closed it, broke a rule (`why` says
    // which) or stopped reading. Called once; the channel sends and reads
    // nothing more. It may destroy the channel.
    void (*closed)(void* data, const std::string& why) = nullptr;
  };

  // Takes `fd` (a connected stream socket), makes it non-blocking and
  // close-on-exec: no process this one starts inherits it.
  Channel(int fd, const Handlers& handlers,
          const ChannelLimits& limits = ChannelLimits());
  ~Channel();
  Channel(const Channel&) = delete;
  Channel& operator=(const Channel&) = delete;

  // Queues a message; larger than one frame, it goes in pieces. False once
  // closed, or when the queue has no room for it (the channel goes on: the
  // caller answers some other way). A peer that takes nothing for
  // stall_ms while bytes wait ends the channel, on idle.
  bool Send(const Json& message);
  bool open() const { return fd_ >= 0 && !closed_; }
  // Ends the channel now, with no callback: nothing is read or sent after,
  // and the fd is closed. Safe inside one of its own handlers.
  void Shutdown();
  size_t queued() const { return queued_; }
  // Bytes a message bigger than kSmallMessage may take now.
  size_t room() const {
    return queued_ < limits_.max_queue ? limits_.max_queue - queued_ : 0;
  }

 private:
  static gboolean OnReadable(gint fd, GIOCondition condition, gpointer data);
  static gboolean OnWritable(gint fd, GIOCondition condition, gpointer data);
  static gboolean OnFailLater(gpointer data);
  static gboolean OnDrain(gpointer data);
  static gboolean OnStallCheck(gpointer data);
  // Handles waiting frames, at most kMessagesPerDispatch, and schedules the
  // rest; ends the channel once the peer has closed and nothing whole is
  // left. False if the channel ended or went.
  bool Process();
  void Fail(const std::string& why);
  void FailLater(const std::string& why);
  void Flush();
  void WatchWrites(bool on);
  enum class Took { Gone, Done, More };
  // Handles frames in `in_`: Gone if the channel ended or went, More if it
  // stopped at kMessagesPerDispatch.
  Took TakeFrames();

  int fd_ = -1;
  Handlers handlers_;
  ChannelLimits limits_;
  bool closed_ = false;
  std::shared_ptr<bool> alive_;
  guint read_source_ = 0;
  guint write_source_ = 0;
  guint fail_source_ = 0;
  guint drain_source_ = 0;
  guint stall_source_ = 0;
  gint64 last_progress_ = 0;  // when bytes last went out (or began waiting)
  std::string fail_why_;
  bool eof_ = false;     // the peer closed; frames may still wait in `in_`
  std::string eof_why_;
  std::string in_;       // bytes read, not yet a whole frame
  std::string message_;  // pieces of the message being put together
  std::deque<std::string> out_;
  size_t out_offset_ = 0;  // sent of out_.front()
  size_t queued_ = 0;
};

}  // namespace control
}  // namespace oc
