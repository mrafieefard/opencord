// The control channel (oc_control.h): JSON values, a bounded parser, and a
// non-blocking framed channel on a GLib main context.

#include "oc_control.h"

#include <algorithm>

#include <errno.h>
#include <fcntl.h>
#include <glib-unix.h>
#include <sys/socket.h>
#include <unistd.h>

#include <cmath>
#include <cstring>

namespace oc {
namespace control {

// --- Json ----------------------------------------------------------------------

Json Json::Bool(bool b) {
  Json j;
  j.type_ = Type::Bool;
  j.bool_ = b;
  return j;
}

Json Json::Int(int64_t i) {
  Json j;
  j.type_ = Type::Int;
  j.int_ = i;
  return j;
}

Json Json::Double(double d) {
  Json j;
  j.type_ = Type::Double;
  j.double_ = d;
  return j;
}

Json Json::String(std::string s) {
  Json j;
  j.type_ = Type::String;
  j.string_ = std::move(s);
  return j;
}

Json Json::Array() {
  Json j;
  j.type_ = Type::Array;
  return j;
}

Json Json::Object() {
  Json j;
  j.type_ = Type::Object;
  return j;
}

Json Json::StringOrNull(const char* s) {
  return s != nullptr ? String(s) : Json();
}

Json Json::Bytes(const uint8_t* data, size_t length) {
  if (data == nullptr) return Json();
  gchar* text = g_base64_encode(data, length);
  Json j = String(text);
  g_free(text);
  return j;
}

Json& Json::set(const std::string& key, Json value) {
  object_.emplace_back(key, std::move(value));
  return *this;
}

Json& Json::push(Json value) {
  array_.push_back(std::move(value));
  return *this;
}

const Json* Json::get(const std::string& key) const {
  if (type_ != Type::Object) return nullptr;
  for (auto& [name, value] : object_)
    if (name == key) return &value;
  return nullptr;
}

// --- Encode --------------------------------------------------------------------

namespace {

void EncodeString(const std::string& raw, std::string* out) {
  const std::string* text = &raw;
  std::string valid;
  if (!g_utf8_validate(raw.data(), static_cast<gssize>(raw.size()), nullptr)) {
    gchar* made = g_utf8_make_valid(raw.data(), static_cast<gssize>(raw.size()));
    valid = made;
    g_free(made);
    text = &valid;
  }
  out->push_back('"');
  out->reserve(out->size() + text->size() + 2);
  const char* p = text->data();
  const char* end = p + text->size();
  while (p < end) {
    // A run that needs no escaping goes in one append (base64 is all one).
    const char* run = p;
    while (run < end && static_cast<unsigned char>(*run) >= 0x20 &&
           *run != '"' && *run != '\\')
      ++run;
    out->append(p, static_cast<size_t>(run - p));
    p = run;
    if (p == end) break;
    unsigned char ch = static_cast<unsigned char>(*p++);
    switch (ch) {
      case '"':
        out->append("\\\"");
        break;
      case '\\':
        out->append("\\\\");
        break;
      case '\n':
        out->append("\\n");
        break;
      case '\r':
        out->append("\\r");
        break;
      case '\t':
        out->append("\\t");
        break;
      default:
        if (ch < 0x20) {
          char escaped[8];
          snprintf(escaped, sizeof(escaped), "\\u%04x", ch);
          out->append(escaped);
        } else {
          out->push_back(static_cast<char>(ch));
        }
    }
  }
  out->push_back('"');
}

void EncodeValue(const Json& value, std::string* out) {
  switch (value.type()) {
    case Json::Type::Null:
      out->append("null");
      break;
    case Json::Type::Bool:
      out->append(value.as_bool() ? "true" : "false");
      break;
    case Json::Type::Int:
      out->append(std::to_string(value.as_int()));
      break;
    case Json::Type::Double: {
      double d = value.as_double();
      if (!std::isfinite(d)) {
        out->append("null");
        break;
      }
      char text[G_ASCII_DTOSTR_BUF_SIZE];
      // Locale-free: GTK sets the user's locale, which may use commas.
      out->append(g_ascii_dtostr(text, sizeof(text), d));
      break;
    }
    case Json::Type::String:
      EncodeString(value.as_string(), out);
      break;
    case Json::Type::Array: {
      out->push_back('[');
      bool first = true;
      for (const Json& item : value.items()) {
        if (!first) out->push_back(',');
        first = false;
        EncodeValue(item, out);
      }
      out->push_back(']');
      break;
    }
    case Json::Type::Object: {
      out->push_back('{');
      bool first = true;
      for (const auto& [key, item] : value.members()) {
        if (!first) out->push_back(',');
        first = false;
        EncodeString(key, out);
        out->push_back(':');
        EncodeValue(item, out);
      }
      out->push_back('}');
      break;
    }
  }
}

}  // namespace

std::string Encode(const Json& value) {
  std::string out;
  EncodeValue(value, &out);
  return out;
}

// --- Parse ---------------------------------------------------------------------

namespace {

class Parser {
 public:
  Parser(const char* text, size_t length) : p_(text), end_(text + length) {}

  bool Document(Json* out, std::string* why) {
    bool ok = Value(out, 0) && (SkipSpace(), p_ == end_);
    if (!ok) *why = why_.empty() ? "not well-formed JSON" : why_;
    return ok;
  }

 private:
  void SkipSpace() {
    while (p_ < end_ && (*p_ == ' ' || *p_ == '\t' || *p_ == '\n' || *p_ == '\r'))
      p_++;
  }

  bool Fail(const char* why) {
    if (why_.empty()) why_ = why;
    return false;
  }

  bool Literal(const char* word) {
    size_t n = strlen(word);
    if (static_cast<size_t>(end_ - p_) < n || memcmp(p_, word, n) != 0)
      return Fail("not well-formed JSON");
    p_ += n;
    return true;
  }

  bool Value(Json* out, int depth) {
    if (++values_ > kMaxValues) return Fail("too many values");
    SkipSpace();
    if (p_ >= end_) return Fail("not well-formed JSON");
    switch (*p_) {
      case '{':
        return ObjectValue(out, depth + 1);
      case '[':
        return ArrayValue(out, depth + 1);
      case '"': {
        std::string s;
        if (!StringValue(&s)) return false;
        *out = Json::String(std::move(s));
        return true;
      }
      case 't':
        *out = Json::Bool(true);
        return Literal("true");
      case 'f':
        *out = Json::Bool(false);
        return Literal("false");
      case 'n':
        *out = Json();
        return Literal("null");
      default:
        return Number(out);
    }
  }

  bool ObjectValue(Json* out, int depth) {
    if (depth > kMaxDepth) return Fail("nested too deep");
    p_++;  // '{'
    *out = Json::Object();
    SkipSpace();
    if (p_ < end_ && *p_ == '}') {
      p_++;
      return true;
    }
    for (;;) {
      SkipSpace();
      if (p_ >= end_ || *p_ != '"') return Fail("not well-formed JSON");
      std::string key;
      if (!StringValue(&key)) return false;
      SkipSpace();
      if (p_ >= end_ || *p_ != ':') return Fail("not well-formed JSON");
      p_++;
      Json item;
      if (!Value(&item, depth)) return false;
      out->set(key, std::move(item));
      SkipSpace();
      if (p_ < end_ && *p_ == ',') {
        p_++;
        continue;
      }
      if (p_ < end_ && *p_ == '}') {
        p_++;
        return true;
      }
      return Fail("not well-formed JSON");
    }
  }

  bool ArrayValue(Json* out, int depth) {
    if (depth > kMaxDepth) return Fail("nested too deep");
    p_++;  // '['
    *out = Json::Array();
    SkipSpace();
    if (p_ < end_ && *p_ == ']') {
      p_++;
      return true;
    }
    for (;;) {
      Json item;
      if (!Value(&item, depth)) return false;
      out->push(std::move(item));
      SkipSpace();
      if (p_ < end_ && *p_ == ',') {
        p_++;
        continue;
      }
      if (p_ < end_ && *p_ == ']') {
        p_++;
        return true;
      }
      return Fail("not well-formed JSON");
    }
  }

  static int Hex(char c) {
    if (c >= '0' && c <= '9') return c - '0';
    if (c >= 'a' && c <= 'f') return c - 'a' + 10;
    if (c >= 'A' && c <= 'F') return c - 'A' + 10;
    return -1;
  }

  bool Hex4(uint32_t* out) {
    if (end_ - p_ < 4) return Fail("a bad \\u escape");
    uint32_t v = 0;
    for (int i = 0; i < 4; i++) {
      int h = Hex(p_[i]);
      if (h < 0) return Fail("a bad \\u escape");
      v = v << 4 | static_cast<uint32_t>(h);
    }
    p_ += 4;
    *out = v;
    return true;
  }

  bool StringValue(std::string* out) {
    p_++;  // '"'
    const char* start = p_;
    for (;;) {
      if (p_ >= end_) return Fail("an unended string");
      unsigned char c = static_cast<unsigned char>(*p_);
      if (c == '"') break;
      if (c < 0x20) return Fail("a control character in a string");
      if (c != '\\') {
        p_++;
        continue;
      }
      out->append(start, p_);
      p_++;
      if (p_ >= end_) return Fail("an unended string");
      char e = *p_++;
      switch (e) {
        case '"':
        case '\\':
        case '/':
          out->push_back(e);
          break;
        case 'b':
          out->push_back('\b');
          break;
        case 'f':
          out->push_back('\f');
          break;
        case 'n':
          out->push_back('\n');
          break;
        case 'r':
          out->push_back('\r');
          break;
        case 't':
          out->push_back('\t');
          break;
        case 'u': {
          uint32_t cp;
          if (!Hex4(&cp)) return false;
          if (cp >= 0xD800 && cp <= 0xDBFF) {
            uint32_t low;
            if (end_ - p_ < 2 || p_[0] != '\\' || p_[1] != 'u')
              return Fail("a lone surrogate");
            p_ += 2;
            if (!Hex4(&low)) return false;
            if (low < 0xDC00 || low > 0xDFFF) return Fail("a lone surrogate");
            cp = 0x10000 + ((cp - 0xD800) << 10) + (low - 0xDC00);
          } else if (cp >= 0xDC00 && cp <= 0xDFFF) {
            return Fail("a lone surrogate");
          }
          // Strings become C strings: NUL would cut them short.
          if (cp == 0) return Fail("NUL in a string");
          char utf8[8];
          int n = g_unichar_to_utf8(cp, utf8);
          out->append(utf8, n);
          break;
        }
        default:
          return Fail("a bad escape");
      }
      start = p_;
    }
    out->append(start, p_);
    p_++;  // '"'
    if (!g_utf8_validate(out->data(), static_cast<gssize>(out->size()), nullptr))
      return Fail("a string that isn't UTF-8");
    return true;
  }

  bool Number(Json* out) {
    const char* start = p_;
    bool integral = true;
    if (p_ < end_ && *p_ == '-') p_++;
    if (p_ >= end_ || !g_ascii_isdigit(*p_)) return Fail("not well-formed JSON");
    if (*p_ == '0') {
      p_++;
    } else {
      while (p_ < end_ && g_ascii_isdigit(*p_)) p_++;
    }
    if (p_ < end_ && *p_ == '.') {
      integral = false;
      p_++;
      if (p_ >= end_ || !g_ascii_isdigit(*p_)) return Fail("a bad number");
      while (p_ < end_ && g_ascii_isdigit(*p_)) p_++;
    }
    if (p_ < end_ && (*p_ == 'e' || *p_ == 'E')) {
      integral = false;
      p_++;
      if (p_ < end_ && (*p_ == '+' || *p_ == '-')) p_++;
      if (p_ >= end_ || !g_ascii_isdigit(*p_)) return Fail("a bad number");
      while (p_ < end_ && g_ascii_isdigit(*p_)) p_++;
    }
    std::string text(start, p_);
    if (integral) {
      errno = 0;
      gchar* stop = nullptr;
      gint64 v = g_ascii_strtoll(text.c_str(), &stop, 10);
      if (errno == 0 && stop && *stop == '\0') {
        *out = Json::Int(v);
        return true;
      }
    }
    double d = g_ascii_strtod(text.c_str(), nullptr);
    if (!std::isfinite(d)) return Fail("a number out of range");
    *out = Json::Double(d);
    return true;
  }

  const char* p_;
  const char* end_;
  size_t values_ = 0;
  std::string why_;
};

}  // namespace

bool Parse(const char* text, size_t length, Json* out, std::string* why) {
  Parser parser(text, length);
  Json value;
  if (!parser.Document(&value, why)) return false;
  *out = std::move(value);
  return true;
}

// --- Field readers -------------------------------------------------------------

bool GetInt(const Json& m, const char* key, int64_t min, int64_t max,
            int64_t* out) {
  const Json* v = m.get(key);
  if (v == nullptr || v->type() != Json::Type::Int) return false;
  if (v->as_int() < min || v->as_int() > max) return false;
  *out = v->as_int();
  return true;
}

bool GetString(const Json& m, const char* key, const std::string** out) {
  const Json* v = m.get(key);
  if (v == nullptr || v->type() != Json::Type::String) return false;
  *out = &v->as_string();
  return true;
}

bool GetStringOrNull(const Json& m, const char* key, const std::string** out) {
  const Json* v = m.get(key);
  if (v != nullptr && v->is_null()) {
    *out = nullptr;
    return true;
  }
  return GetString(m, key, out);
}

bool GetBool(const Json& m, const char* key, bool* out) {
  const Json* v = m.get(key);
  if (v == nullptr || v->type() != Json::Type::Bool) return false;
  *out = v->as_bool();
  return true;
}

bool GetNumber(const Json& m, const char* key, double* out) {
  const Json* v = m.get(key);
  if (v == nullptr ||
      (v->type() != Json::Type::Int && v->type() != Json::Type::Double))
    return false;
  *out = v->as_double();
  return std::isfinite(*out);
}

bool GetBytes(const Json& m, const char* key, size_t max,
              std::vector<uint8_t>* out, bool* present) {
  const Json* v = m.get(key);
  if (v != nullptr && v->is_null()) {
    *present = false;
    out->clear();
    return true;
  }
  if (v == nullptr || v->type() != Json::Type::String) return false;
  const std::string& text = v->as_string();
  // Base64 is 4 characters for 3 bytes: refuse before decoding.
  if (text.size() / 4 * 3 > max + 3) return false;
  for (unsigned char c : text)
    if (!(g_ascii_isalnum(c) || c == '+' || c == '/' || c == '='))
      return false;
  gsize length = 0;
  guchar* data = g_base64_decode(text.c_str(), &length);
  if (length > max) {
    g_free(data);
    return false;
  }
  out->assign(data, data + length);
  g_free(data);
  *present = true;
  return true;
}

bool GetStrings(const Json& m, const char* key, size_t max,
                std::vector<std::string>* out) {
  const Json* v = m.get(key);
  if (v == nullptr || v->type() != Json::Type::Array || v->items().size() > max)
    return false;
  out->clear();
  for (const Json& item : v->items()) {
    if (item.type() != Json::Type::String) return false;
    out->push_back(item.as_string());
  }
  return true;
}

// --- Channel -------------------------------------------------------------------

namespace {
constexpr size_t kReadChunk = 64 * 1024;
constexpr uint32_t kMoreBit = 0x80000000u;
}  // namespace

Channel::Channel(int fd, const Handlers& handlers, const ChannelLimits& limits)
    : fd_(fd), handlers_(handlers), limits_(limits),
      alive_(std::make_shared<bool>(true)) {
  int flags = fcntl(fd_, F_GETFL);
  if (flags >= 0) fcntl(fd_, F_SETFL, flags | O_NONBLOCK);
  int fd_flags = fcntl(fd_, F_GETFD);
  if (fd_flags >= 0) fcntl(fd_, F_SETFD, fd_flags | FD_CLOEXEC);
  read_source_ = g_unix_fd_add_full(
      kReadPriority, fd_, static_cast<GIOCondition>(G_IO_IN | G_IO_HUP | G_IO_ERR),
      OnReadable, this, nullptr);
}

Channel::~Channel() {
  *alive_ = false;
  if (read_source_ != 0) g_source_remove(read_source_);
  if (write_source_ != 0) g_source_remove(write_source_);
  if (fail_source_ != 0) g_source_remove(fail_source_);
  if (drain_source_ != 0) g_source_remove(drain_source_);
  if (stall_source_ != 0) g_source_remove(stall_source_);
  if (fd_ >= 0) close(fd_);
}

void Channel::Fail(const std::string& why) {
  if (closed_) return;
  closed_ = true;
  if (read_source_ != 0) {
    g_source_remove(read_source_);
    read_source_ = 0;
  }
  WatchWrites(false);
  if (fail_source_ != 0) {
    g_source_remove(fail_source_);
    fail_source_ = 0;
  }
  if (drain_source_ != 0) {
    g_source_remove(drain_source_);
    drain_source_ = 0;
  }
  out_.clear();
  queued_ = 0;
  in_.clear();
  in_.shrink_to_fit();
  message_.clear();
  message_.shrink_to_fit();
  // Last: it may destroy the channel.
  if (handlers_.closed != nullptr) handlers_.closed(handlers_.data, why);
}

void Channel::Shutdown() {
  if (closed_) return;
  closed_ = true;
  if (read_source_ != 0) {
    g_source_remove(read_source_);
    read_source_ = 0;
  }
  WatchWrites(false);
  if (fail_source_ != 0) {
    g_source_remove(fail_source_);
    fail_source_ = 0;
  }
  if (drain_source_ != 0) {
    g_source_remove(drain_source_);
    drain_source_ = 0;
  }
  out_.clear();
  queued_ = 0;
  in_.clear();
  message_.clear();
  if (fd_ >= 0) {
    close(fd_);
    fd_ = -1;
  }
}

void Channel::FailLater(const std::string& why) {
  if (closed_ || fail_source_ != 0) return;
  fail_why_ = why;
  fail_source_ = g_idle_add(OnFailLater, this);
}

gboolean Channel::OnFailLater(gpointer data) {
  auto* self = static_cast<Channel*>(data);
  self->fail_source_ = 0;
  self->Fail(self->fail_why_);
  return G_SOURCE_REMOVE;
}

bool Channel::Send(const Json& message) {
  if (closed_ || fd_ < 0) return false;
  std::string body = Encode(message);
  // One the other side would refuse is refused here, and the channel goes
  // on: the caller answers some other way.
  if (body.size() > limits_.max_send_message) return false;
  size_t pieces = body.empty() ? 1 : (body.size() + limits_.max_frame - 1) /
                                         limits_.max_frame;
  size_t size = body.size() + pieces * 4;
  if (queued_ + size > limits_.max_queue &&
      (size > kSmallMessage ||
       queued_ + size > limits_.max_queue + kSmallReserve))
    return false;
  std::string framed;
  framed.reserve(size);
  size_t at = 0;
  do {
    size_t n = std::min(limits_.max_frame, body.size() - at);
    uint32_t header = static_cast<uint32_t>(n);
    if (at + n < body.size()) header |= kMoreBit;
    char h[4] = {static_cast<char>(header & 0xff),
                 static_cast<char>((header >> 8) & 0xff),
                 static_cast<char>((header >> 16) & 0xff),
                 static_cast<char>((header >> 24) & 0xff)};
    framed.append(h, 4);
    framed.append(body, at, n);
    at += n;
  } while (at < body.size());
  queued_ += framed.size();
  out_.push_back(std::move(framed));
  Flush();
  return true;
}

void Channel::Flush() {
  while (!out_.empty()) {
    const std::string& front = out_.front();
    ssize_t n = send(fd_, front.data() + out_offset_, front.size() - out_offset_,
                     MSG_NOSIGNAL | MSG_DONTWAIT);
    if (n < 0) {
      if (errno == EINTR) continue;
      if (errno == EAGAIN || errno == EWOULDBLOCK) {
        WatchWrites(true);
        return;
      }
      FailLater(std::string("can't write: ") + g_strerror(errno));
      return;
    }
    out_offset_ += static_cast<size_t>(n);
    queued_ -= static_cast<size_t>(n);
    if (n > 0) last_progress_ = g_get_monotonic_time();
    if (out_offset_ == front.size()) {
      out_.pop_front();
      out_offset_ = 0;
    }
  }
  WatchWrites(false);
}

void Channel::WatchWrites(bool on) {
  if (on && write_source_ == 0 && !closed_) {
    write_source_ = g_unix_fd_add(
        fd_, static_cast<GIOCondition>(G_IO_OUT | G_IO_HUP | G_IO_ERR),
        OnWritable, this);
    // Bytes begin waiting: the peer has stall_ms to take some.
    last_progress_ = g_get_monotonic_time();
    if (stall_source_ == 0)
      stall_source_ = g_timeout_add(std::max(limits_.stall_ms / 4, 50u),
                                    OnStallCheck, this);
  } else if (!on) {
    if (write_source_ != 0) {
      g_source_remove(write_source_);
      write_source_ = 0;
    }
    if (stall_source_ != 0) {
      g_source_remove(stall_source_);
      stall_source_ = 0;
    }
  }
}

gboolean Channel::OnStallCheck(gpointer data) {
  auto* self = static_cast<Channel*>(data);
  gint64 idle = g_get_monotonic_time() - self->last_progress_;
  if (self->out_.empty() || idle < gint64{self->limits_.stall_ms} * 1000)
    return G_SOURCE_CONTINUE;
  self->stall_source_ = 0;
  self->FailLater("the other side stopped reading (" +
                  std::to_string(self->queued_ >> 20) + " MiB waiting, " +
                  std::to_string(idle / 1000) + " ms without taking any)");
  return G_SOURCE_REMOVE;
}

gboolean Channel::OnWritable(gint, GIOCondition, gpointer data) {
  auto* self = static_cast<Channel*>(data);
  std::weak_ptr<bool> alive = self->alive_;
  self->Flush();
  // Flush removes this source when the queue is empty.
  if (alive.expired() || self->write_source_ == 0) return G_SOURCE_REMOVE;
  return G_SOURCE_CONTINUE;
}

gboolean Channel::OnReadable(gint, GIOCondition, gpointer data) {
  auto* self = static_cast<Channel*>(data);
  std::weak_ptr<bool> alive = self->alive_;
  bool ended = false;
  std::string error;
  size_t read_now = 0;
  char chunk[kReadChunk];
  // At most a frame and its header waiting, plus this wake-up's reads.
  while (read_now < kReadPerWakeup &&
         self->in_.size() < self->limits_.max_frame + 4 + kReadPerWakeup) {
    ssize_t n = recv(self->fd_, chunk, sizeof(chunk), MSG_DONTWAIT);
    if (n > 0) {
      self->in_.append(chunk, static_cast<size_t>(n));
      read_now += static_cast<size_t>(n);
      continue;
    }
    if (n == 0) {
      ended = true;
    } else if (errno == EINTR) {
      continue;
    } else if (errno != EAGAIN && errno != EWOULDBLOCK) {
      ended = true;
      error = std::string("can't read: ") + g_strerror(errno);
    }
    break;
  }
  if (ended) {
    self->eof_ = true;
    self->eof_why_ =
        error.empty() ? "the other side closed the channel" : error;
    self->read_source_ = 0;  // this source ends with the return
    self->Process();
    return G_SOURCE_REMOVE;
  }
  if (!self->Process()) return G_SOURCE_REMOVE;  // ended, or gone
  if (alive.expired()) return G_SOURCE_REMOVE;
  return G_SOURCE_CONTINUE;
}

gboolean Channel::OnDrain(gpointer data) {
  auto* self = static_cast<Channel*>(data);
  self->drain_source_ = 0;
  self->Process();
  return G_SOURCE_REMOVE;
}

bool Channel::Process() {
  Took took = TakeFrames();
  if (took == Took::Gone) return false;
  if (took == Took::More) {
    if (drain_source_ == 0)
      drain_source_ = g_idle_add_full(kReadPriority, OnDrain, this, nullptr);
    return true;
  }
  if (eof_) {
    Fail(eof_why_);
    return false;
  }
  return true;
}

Channel::Took Channel::TakeFrames() {
  if (closed_) return Took::Gone;
  std::weak_ptr<bool> alive = alive_;
  size_t at = 0;
  size_t handled = 0;
  Took took = Took::Done;
  while (in_.size() - at >= 4) {
    if (handled == kMessagesPerDispatch) {
      took = Took::More;
      break;
    }
    const auto* h = reinterpret_cast<const unsigned char*>(in_.data() + at);
    uint32_t header = h[0] | h[1] << 8 | h[2] << 16 |
                      static_cast<uint32_t>(h[3]) << 24;
    size_t length = header & ~kMoreBit;
    bool more = (header & kMoreBit) != 0;
    if (length > limits_.max_frame) {
      Fail("a frame of " + std::to_string(length) + " bytes, over the " +
           std::to_string(limits_.max_frame) + "-byte cap");
      return Took::Gone;
    }
    if (in_.size() - at - 4 < length) break;
    if (message_.size() + length > limits_.max_message) {
      Fail("a message over the " + std::to_string(limits_.max_message >> 20) +
           " MiB cap");
      return Took::Gone;
    }
    message_.append(in_, at + 4, length);
    at += 4 + length;
    if (more) continue;
    Json message;
    std::string why;
    bool parsed = Parse(message_.data(), message_.size(), &message, &why);
    message_.clear();
    if (message_.capacity() > limits_.max_frame) message_.shrink_to_fit();
    if (!parsed) {
      Fail("a message that isn't allowed JSON: " + why);
      return Took::Gone;
    }
    if (message.type() != Json::Type::Object) {
      Fail("a message that isn't a JSON object");
      return Took::Gone;
    }
    ++handled;
    if (handlers_.message != nullptr) handlers_.message(handlers_.data, message);
    if (alive.expired() || closed_) return Took::Gone;
  }
  in_.erase(0, at);
  if (in_.capacity() > 2 * (limits_.max_frame + 4) &&
      in_.size() < limits_.max_frame)
    in_.shrink_to_fit();
  return took;
}

}  // namespace control
}  // namespace oc
