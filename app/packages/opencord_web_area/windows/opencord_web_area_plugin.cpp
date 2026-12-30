// The `opencord/web_area` channel on Windows (web apps plan Task 6): the
// protocol of lib/src/channel_platform.dart over WebView2, one controller
// per area.
//
// The page is drawn inside Flutter (plugin pages plan Task 11): a
// composition controller draws into a visual that capture.cpp copies into a
// Flutter texture, and the app sends the page its pointer input. That runs
// on whatever adapter Flutter draws with, the software one on a PC without a
// GPU driver included. Where it can't start (Flutter drawing in software,
// no Graphics Capture), the area is a child window of the Flutter view as
// before, and the app log says why.
//
// The page reaches nothing on its own: its scheme's requests go to the app
// (`WebResourceRequested`); navigation stays in its origin (a web link
// becomes `openLink`); WebRTC can't reach anything but proxies (browser
// arguments) and the bridge removes it; permissions, downloads, password
// prompts and the default dialogs are off; dialogs go through the app.
//
// One environment for the app, its user data under
// `<storageRoot>/webview2` (never beside the exe, which is read-only under
// Program Files), and one profile per storage id.
//
// Maps and when their entries leave: `areas_` on `dispose` and with the
// plugin; each area's `fetches_`, `dialogs_`, the snapshot's call and the
// note's call when answered or when the area goes (answered or completed
// then).

#include "include/opencord_web_area/opencord_web_area_plugin_c_api.h"

// clang-format off
#include <windows.h>
// clang-format on
#include <flutter/method_channel.h>
#include <flutter/method_result_functions.h>
#include <flutter/plugin_registrar_windows.h>
#include <flutter/standard_method_codec.h>
#include <flutter_windows.h>
#include <objidl.h>
#include <shlobj.h>
#include <shlwapi.h>
#include <wrl.h>

#include <WebView2.h>
// The SDK's options header names parameters like the members they set
// (C4458), and Flutter builds plugins with /W4 /WX.
#pragma warning(push)
#pragma warning(disable : 4458)
#include <WebView2EnvironmentOptions.h>
#pragma warning(pop)

#include "capture.h"

#include <chrono>
#include <cmath>
#include <cstdio>
#include <filesystem>
#include <functional>
#include <map>
#include <memory>
#include <optional>
#include <string>
#include <utility>
#include <vector>

using Microsoft::WRL::Callback;
using Microsoft::WRL::ComPtr;
using flutter::EncodableList;
using flutter::EncodableMap;
using flutter::EncodableValue;

namespace {

constexpr wchar_t kScheme[] = L"opencord-plugin";
constexpr char kChannel[] = "opencord/web_area";
// WebRTC may only use a proxy, so it can't show the viewer's address.
constexpr wchar_t kBrowserArguments[] =
    L"--webrtc-ip-handling-policy=disable_non_proxied_udp "
    L"--force-webrtc-ip-handling-policy";

std::wstring Wide(const std::string& text) {
  if (text.empty()) return std::wstring();
  int size = MultiByteToWideChar(CP_UTF8, 0, text.data(),
                                 static_cast<int>(text.size()), nullptr, 0);
  std::wstring out(size, L'\0');
  MultiByteToWideChar(CP_UTF8, 0, text.data(), static_cast<int>(text.size()),
                      out.data(), size);
  return out;
}

std::string Narrow(const wchar_t* text) {
  if (text == nullptr || *text == L'\0') return std::string();
  int size =
      WideCharToMultiByte(CP_UTF8, 0, text, -1, nullptr, 0, nullptr, nullptr);
  std::string out(size > 0 ? size - 1 : 0, '\0');
  WideCharToMultiByte(CP_UTF8, 0, text, -1, out.data(), size, nullptr,
                      nullptr);
  return out;
}

// Frees a string WebView2 allocated.
struct CoString {
  LPWSTR value = nullptr;
  ~CoString() { CoTaskMemFree(value); }
  LPWSTR* put() { return &value; }
  std::string narrow() const { return Narrow(value); }
};

const EncodableValue* Find(const EncodableMap& map, const char* key) {
  auto found = map.find(EncodableValue(key));
  return found == map.end() ? nullptr : &found->second;
}

std::string StringOf(const EncodableMap& map, const char* key) {
  const EncodableValue* value = Find(map, key);
  if (value == nullptr) return std::string();
  if (const auto* text = std::get_if<std::string>(value)) return *text;
  return std::string();
}

int64_t IntOf(const EncodableMap& map, const char* key, int64_t otherwise) {
  const EncodableValue* value = Find(map, key);
  if (value == nullptr) return otherwise;
  if (const auto* v = std::get_if<int32_t>(value)) return *v;
  if (const auto* v = std::get_if<int64_t>(value)) return *v;
  if (const auto* v = std::get_if<double>(value)) return static_cast<int64_t>(*v);
  return otherwise;
}

double DoubleOf(const EncodableMap& map, const char* key) {
  const EncodableValue* value = Find(map, key);
  if (value == nullptr) return 0;
  if (const auto* v = std::get_if<double>(value)) return *v;
  if (const auto* v = std::get_if<int32_t>(value)) return *v;
  if (const auto* v = std::get_if<int64_t>(value)) return static_cast<double>(*v);
  return 0;
}

bool BoolOf(const EncodableMap& map, const char* key) {
  const EncodableValue* value = Find(map, key);
  if (value == nullptr) return false;
  if (const auto* v = std::get_if<bool>(value)) return *v;
  return false;
}

// `text` as a JSON string, quotes included.
std::string JsonString(const std::string& text) {
  std::string out = "\"";
  for (char c : text) {
    switch (c) {
      case '"':
        out += "\\\"";
        break;
      case '\\':
        out += "\\\\";
        break;
      case '\n':
        out += "\\n";
        break;
      case '\r':
        out += "\\r";
        break;
      case '\t':
        out += "\\t";
        break;
      default:
        if (static_cast<unsigned char>(c) < 0x20) {
          char escaped[8];
          snprintf(escaped, sizeof(escaped), "\\u%04x",
                   static_cast<unsigned int>(static_cast<unsigned char>(c)));
          out += escaped;
        } else {
          out += c;
        }
    }
  }
  return out + "\"";
}

struct Shortcut {
  int64_t key;
  bool control, shift, alt, meta;
};

std::vector<Shortcut> ShortcutsOf(const EncodableMap& map) {
  std::vector<Shortcut> list;
  const EncodableValue* given = Find(map, "shortcuts");
  const auto* items = given ? std::get_if<EncodableList>(given) : nullptr;
  if (items == nullptr) return list;
  for (const auto& item : *items) {
    const auto* entry = std::get_if<EncodableMap>(&item);
    if (entry == nullptr) continue;
    list.push_back(Shortcut{IntOf(*entry, "key", 0), BoolOf(*entry, "control"),
                            BoolOf(*entry, "shift"), BoolOf(*entry, "alt"),
                            BoolOf(*entry, "meta")});
  }
  return list;
}

// Flutter's logical key id for a virtual key; 0 when not known.
int64_t LogicalKey(UINT key) {
  if (key >= 'A' && key <= 'Z') return 'a' + (key - 'A');
  if (key >= '0' && key <= '9') return key;
  if (key >= VK_F1 && key <= VK_F12) return 0x00100000801 + (key - VK_F1);
  switch (key) {
    case VK_ESCAPE:
      return 0x0010000001b;
    case VK_TAB:
      return 0x00100000009;
    case VK_RETURN:
      return 0x0010000000d;
    case VK_BACK:
      return 0x00100000008;
    case VK_DELETE:
      return 0x0010000007f;
    case VK_DOWN:
      return 0x00100000301;
    case VK_LEFT:
      return 0x00100000302;
    case VK_RIGHT:
      return 0x00100000303;
    case VK_UP:
      return 0x00100000304;
    case VK_END:
      return 0x00100000305;
    case VK_HOME:
      return 0x00100000306;
    case VK_NEXT:
      return 0x00100000307;
    case VK_PRIOR:
      return 0x00100000308;
    case VK_SPACE:
      return 0x20;
    case VK_OEM_COMMA:
      return ',';
    case VK_OEM_PERIOD:
      return '.';
    case VK_OEM_MINUS:
      return '-';
    case VK_OEM_PLUS:
      return '=';
    case VK_OEM_2:
      return '/';
    default:
      return 0;
  }
}

int64_t FolderSize(const std::filesystem::path& path) {
  std::error_code error;
  int64_t total = 0;
  if (!std::filesystem::exists(path, error)) return 0;
  for (auto it = std::filesystem::recursive_directory_iterator(
           path, std::filesystem::directory_options::skip_permission_denied,
           error);
       !error && it != std::filesystem::recursive_directory_iterator();
       it.increment(error)) {
    if (it->is_regular_file(error)) {
      total += static_cast<int64_t>(it->file_size(error));
    }
  }
  return total;
}

bool SafeId(const std::string& id) {
  if (id.empty() || id.size() > 64) return false;
  for (char c : id) {
    bool fine = (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') ||
                (c >= '0' && c <= '9') || c == '-' || c == '_';
    if (!fine) return false;
  }
  return true;
}

// The name Flutter knows for the page's cursor (`webAreaCursors` in
// platform.dart); a cursor of the page's own is the arrow.
const char* CursorName(UINT32 id) {
  struct Known {
    LPCWSTR cursor;
    const char* name;
  };
  static const Known kKnown[] = {
      {IDC_IBEAM, "text"},
      {IDC_WAIT, "wait"},
      {IDC_CROSS, "precise"},
      {IDC_HAND, "click"},
      {IDC_APPSTARTING, "progress"},
      {IDC_SIZEALL, "move"},
      {IDC_NO, "forbidden"},
      {IDC_HELP, "help"},
      {IDC_SIZENS, "resizeUpDown"},
      {IDC_SIZEWE, "resizeLeftRight"},
      {IDC_SIZENWSE, "resizeUpLeftDownRight"},
      {IDC_SIZENESW, "resizeUpRightDownLeft"},
  };
  for (const Known& known : kKnown) {
    if (id == static_cast<UINT32>(reinterpret_cast<ULONG_PTR>(known.cursor))) {
      return known.name;
    }
  }
  return "basic";
}

// Flutter's mouse buttons (kPrimaryButton, kSecondaryButton,
// kMiddleMouseButton) and what WebView2 takes for each.
struct MouseButton {
  int64_t bit;
  COREWEBVIEW2_MOUSE_EVENT_VIRTUAL_KEYS key;
  COREWEBVIEW2_MOUSE_EVENT_KIND down;
  COREWEBVIEW2_MOUSE_EVENT_KIND up;
};
constexpr MouseButton kMouseButtons[] = {
    {1, COREWEBVIEW2_MOUSE_EVENT_VIRTUAL_KEYS_LEFT_BUTTON,
     COREWEBVIEW2_MOUSE_EVENT_KIND_LEFT_BUTTON_DOWN,
     COREWEBVIEW2_MOUSE_EVENT_KIND_LEFT_BUTTON_UP},
    {2, COREWEBVIEW2_MOUSE_EVENT_VIRTUAL_KEYS_RIGHT_BUTTON,
     COREWEBVIEW2_MOUSE_EVENT_KIND_RIGHT_BUTTON_DOWN,
     COREWEBVIEW2_MOUSE_EVENT_KIND_RIGHT_BUTTON_UP},
    {4, COREWEBVIEW2_MOUSE_EVENT_VIRTUAL_KEYS_MIDDLE_BUTTON,
     COREWEBVIEW2_MOUSE_EVENT_KIND_MIDDLE_BUTTON_DOWN,
     COREWEBVIEW2_MOUSE_EVENT_KIND_MIDDLE_BUTTON_UP},
};

COREWEBVIEW2_MOUSE_EVENT_VIRTUAL_KEYS KeysOf(int64_t buttons) {
  COREWEBVIEW2_MOUSE_EVENT_VIRTUAL_KEYS keys =
      COREWEBVIEW2_MOUSE_EVENT_VIRTUAL_KEYS_NONE;
  for (const MouseButton& button : kMouseButtons) {
    if (buttons & button.bit) keys |= button.key;
  }
  if (GetKeyState(VK_SHIFT) & 0x8000) {
    keys |= COREWEBVIEW2_MOUSE_EVENT_VIRTUAL_KEYS_SHIFT;
  }
  if (GetKeyState(VK_CONTROL) & 0x8000) {
    keys |= COREWEBVIEW2_MOUSE_EVENT_VIRTUAL_KEYS_CONTROL;
  }
  return keys;
}

// Wheel units per pixel of Flutter's scroll: Flutter turns one notch
// (WHEEL_DELTA) into `lines * 100 / 3` pixels, as Chromium does
// (flutter_window.cc), so this gives the page the wheel's own steps.
// `setting`: a sideways wheel turns SPI_GETWHEELSCROLLCHARS into pixels.
double WheelPerPixel(UINT setting = SPI_GETWHEELSCROLLLINES) {
  UINT lines = 3;
  SystemParametersInfoW(setting, 0, &lines, 0);
  if (lines == 0 || lines == WHEEL_PAGESCROLL) lines = 3;
  return WHEEL_DELTA / (lines * 100.0 / 3.0);
}

class Plugin;

// The child window each area's view lives in, at the visible part of its
// frame: Windows clips a child window to its parent, so a page scrolled
// half out of sight is cropped, not reflowed.
HWND MakeHost(HWND parent) {
  static const wchar_t kClass[] = L"OpencordWebAreaHost";
  static bool registered = false;
  if (!registered) {
    WNDCLASSW type{};
    type.lpfnWndProc = DefWindowProcW;
    type.hInstance = GetModuleHandle(nullptr);
    type.lpszClassName = kClass;
    RegisterClassW(&type);
    registered = true;
  }
  return CreateWindowExW(0, kClass, L"", WS_CHILD | WS_CLIPCHILDREN |
                         WS_CLIPSIBLINGS, 0, 0, 1, 1, parent, nullptr,
                         GetModuleHandle(nullptr), nullptr);
}

// The last press inside any area, for `sincePressMs`: the page's window
// lives in WebView2's process, so a low-level hook on this thread sees its
// presses.
struct Presses {
  HHOOK mouse = nullptr;
  std::function<void(POINT)> on_press;
};
Presses& presses() {
  static Presses p;
  return p;
}

LRESULT CALLBACK MouseHook(int code, WPARAM wparam, LPARAM lparam) {
  if (code == HC_ACTION &&
      (wparam == WM_LBUTTONDOWN || wparam == WM_RBUTTONDOWN ||
       wparam == WM_MBUTTONDOWN)) {
    const auto* info = reinterpret_cast<const MSLLHOOKSTRUCT*>(lparam);
    if (presses().on_press) presses().on_press(info->pt);
  }
  return CallNextHookEx(nullptr, code, wparam, lparam);
}

class Area {
 public:
  Area(Plugin* plugin, int64_t id, std::string origin)
      : plugin_(plugin), id_(id), origin_(std::move(origin)) {}
  ~Area();

  // `restore_url`, when it's a page of the origin, loads instead of
  // `entry`, and is scrolled to `scroll_x`, `scroll_y` once it has loaded.
  // With `gpu`, the page is drawn into a texture if it can be.
  void Start(ICoreWebView2Environment* environment, HWND parent,
             opencord_web_area::Gpu* gpu, const std::string& storage_id,
             const std::string& entry,
             const std::string& script, bool dev_tools,
             const std::string& restore_url, double scroll_x, double scroll_y,
             std::unique_ptr<flutter::MethodResult<EncodableValue>> result);

  void SetFrame(double x, double y, double width, double height, double clip_x,
                double clip_y, double clip_width, double clip_height,
                bool visible, double top_radius, double bottom_radius,
                bool interactive);
  void Post(const std::string& json);
  void Reload();
  void Focus();
  void Snapshot(std::unique_ptr<flutter::MethodResult<EncodableValue>> result);
  void TakeNote(const std::string& script, int64_t wait_ms,
                std::unique_ptr<flutter::MethodResult<EncodableValue>> result);
  void SetShortcuts(std::vector<Shortcut> shortcuts) {
    shortcuts_ = std::move(shortcuts);
  }
  void Pressed(POINT point);
  // Pointer input for a page drawn in a texture.
  void Pointer(const EncodableMap& event);
  // Files dropped on a page drawn in a texture, at `x`, `y` in it.
  void Drop(double x, double y, const std::vector<std::string>& paths);

 private:
  using Pending = std::shared_ptr<flutter::MethodResult<EncodableValue>>;
  bool StartComposed(ICoreWebView2Environment10* environment,
                     ICoreWebView2ControllerOptions* options,
                     opencord_web_area::Gpu* gpu, const std::string& first,
                     const std::string& script, bool dev_tools,
                     Pending pending);
  void StartWindowed(ICoreWebView2Environment10* environment,
                     ICoreWebView2ControllerOptions* options,
                     const std::string& first, const std::string& script,
                     bool dev_tools, Pending pending);
  void SetComposedFrame(const RECT& frame, double scale, bool visible,
                        bool interactive);
  void Mouse(const std::string& phase, POINT point, int64_t buttons,
             double dx, double dy);
  void Touch(bool pen, const std::string& phase, int64_t pointer,
             POINT point);
  void PressedHere();
  double Scale() const { return FlutterDesktopGetDpiForHWND(parent_) / 96.0; }
  bool SameOrigin(const std::string& uri) const;
  bool UnderOrigin(const std::string& uri) const;
  void GiveBackKeys();
  void SetInteractive(bool interactive);
  void RoundCorners(const RECT& frame, LONG top, LONG bottom);
  int64_t SincePress() const;
  EncodableMap Args() const { return EncodableMap{{"area", id_}}; }
  void Answer(ICoreWebView2WebResourceRequestedEventArgs* args,
              ICoreWebView2Deferral* deferral, const EncodableValue* reply);
  void Wire(const std::string& script, bool dev_tools);

  Plugin* plugin_;
  int64_t id_;
  std::string origin_;
  HWND parent_ = nullptr;
  HWND host_ = nullptr;
  ComPtr<ICoreWebView2Environment> environment_;
  ComPtr<ICoreWebView2Controller> controller_;
  ComPtr<ICoreWebView2> view_;
  // Drawn in a texture: the capture, the controller that takes input, and
  // what makes touch and pen events.
  std::unique_ptr<opencord_web_area::Capture> capture_;
  ComPtr<ICoreWebView2CompositionController> composition_;
  ComPtr<ICoreWebView2Environment3> pointer_infos_;
  // Flutter's mouse buttons as WebView2 last heard them.
  int64_t buttons_ = 0;
  // The part of a wheel unit a touchpad's scroll has not been sent yet.
  double pan_rest_x_ = 0, pan_rest_y_ = 0;
  // The touch or pen that went down first, while any is down.
  std::optional<int64_t> primary_;
  double scale_ = 0;
  std::vector<Shortcut> shortcuts_;
  std::optional<std::chrono::steady_clock::time_point> last_press_;
  // The visible part, in the Flutter view's physical pixels.
  RECT shown_{0, 0, 1, 1};
  bool interactive_ = true;
  bool closed_ = false;
  // Expires with the area. A late answer asks this before it reads any
  // member: the area may be gone, or another one at its address.
  std::shared_ptr<void> alive_ = std::make_shared<int>(0);
  bool focused_ = false;
  // What's waiting for Dart or WebView2, completed when the area goes.
  std::vector<ComPtr<ICoreWebView2Deferral>> waiting_;
  std::vector<std::unique_ptr<flutter::MethodResult<EncodableValue>>> shots_;
  std::vector<std::unique_ptr<flutter::MethodResult<EncodableValue>>> notes_;
  // Where a page loaded from a note scrolls once it has loaded.
  std::optional<std::pair<double, double>> scroll_to_;
};

class Plugin : public flutter::Plugin {
 public:
  explicit Plugin(flutter::PluginRegistrarWindows* registrar);
  ~Plugin() override;

  flutter::MethodChannel<EncodableValue>* channel() { return channel_.get(); }
  bool Has(Area* area) const {
    for (const auto& [id, owned] : areas_) {
      if (owned.get() == area) return true;
    }
    return false;
  }

  // Calls Dart; `reply` gets the answer, or null after an error.
  void Ask(const char* method, EncodableMap args,
           std::function<void(const EncodableValue*)> reply) {
    auto handler = std::make_unique<flutter::MethodResultFunctions<EncodableValue>>(
        [reply](const EncodableValue* value) { reply(value); },
        [reply](const std::string&, const std::string&, const EncodableValue*) {
          reply(nullptr);
        },
        [reply]() { reply(nullptr); });
    channel_->InvokeMethod(method,
                           std::make_unique<EncodableValue>(std::move(args)),
                           std::move(handler));
  }
  void Tell(const char* method, EncodableMap args) {
    channel_->InvokeMethod(method,
                           std::make_unique<EncodableValue>(std::move(args)));
  }
  // A line for the app log.
  void Log(const std::string& message) {
    Tell("log", EncodableMap{{EncodableValue("message"),
                              EncodableValue(message)}});
  }

 private:
  void Handle(const flutter::MethodCall<EncodableValue>& call,
              std::unique_ptr<flutter::MethodResult<EncodableValue>> result);
  void Create(const EncodableMap& args,
              std::unique_ptr<flutter::MethodResult<EncodableValue>> result);
  void WatchPresses();
  opencord_web_area::Gpu* TextureGpu();
  HWND ViewWindow() const {
    return registrar_->GetView() ? registrar_->GetView()->GetNativeWindow()
                                 : nullptr;
  }

  flutter::PluginRegistrarWindows* registrar_;
  std::unique_ptr<flutter::MethodChannel<EncodableValue>> channel_;
  // Before `areas_`, so it goes after them.
  std::unique_ptr<opencord_web_area::Gpu> gpu_;
  bool gpu_tried_ = false;
  std::map<int64_t, std::unique_ptr<Area>> areas_;
  ComPtr<ICoreWebView2Environment> environment_;
  std::wstring environment_folder_;
  // Creates waiting for the environment.
  std::vector<std::function<void()>> waiting_for_environment_;
  bool making_environment_ = false;
  HRESULT environment_error_ = S_OK;
};

// --- Area ------------------------------------------------------------------

// A hidden or closed window keeps the keyboard: hand it to Flutter's.
void Area::GiveBackKeys() {
  if (focused_ && parent_ != nullptr) SetFocus(parent_);
}

Area::~Area() {
  closed_ = true;
  GiveBackKeys();
  for (auto& deferral : waiting_) deferral->Complete();
  waiting_.clear();
  for (auto& shot : shots_) shot->Success(EncodableValue());
  shots_.clear();
  for (auto& note : notes_) note->Success(EncodableValue());
  notes_.clear();
  if (controller_) controller_->Close();
  if (host_ != nullptr) DestroyWindow(host_);
}

bool Area::SameOrigin(const std::string& uri) const {
  if (uri.compare(0, origin_.size(), origin_) != 0) return false;
  if (uri.size() == origin_.size()) return true;
  char next = uri[origin_.size()];
  return next == '/' || next == '?' || next == '#';
}

// A page of the origin: `<origin>/…`.
bool Area::UnderOrigin(const std::string& uri) const {
  return uri.size() > origin_.size() &&
         uri.compare(0, origin_.size(), origin_) == 0 &&
         uri[origin_.size()] == '/';
}

int64_t Area::SincePress() const {
  if (!last_press_) return -1;
  return std::chrono::duration_cast<std::chrono::milliseconds>(
             std::chrono::steady_clock::now() - *last_press_)
      .count();
}

void Area::Pressed(POINT point) {
  if (composition_) {
    // Drawn inside Flutter, which doesn't take the keyboard on a press: a
    // press in its window off the page's visible part takes it back. One
    // drawn over the page covers it, and a covered page gives the keyboard
    // back itself (SetInteractive).
    POINT local = point;
    RECT client{};
    ScreenToClient(parent_, &local);
    GetClientRect(parent_, &client);
    if (PtInRect(&client, local) && !PtInRect(&shown_, local)) GiveBackKeys();
    return;
  }
  // A press on a preview is the app's, not the page's.
  if (!controller_ || !interactive_) return;
  BOOL visible = FALSE;
  controller_->get_IsVisible(&visible);
  if (!visible) return;
  POINT local = point;
  ScreenToClient(parent_, &local);
  if (PtInRect(&shown_, local)) last_press_ = std::chrono::steady_clock::now();
}

void Area::Start(
    ICoreWebView2Environment* environment, HWND parent,
    opencord_web_area::Gpu* gpu, const std::string& storage_id,
    const std::string& entry, const std::string& script, bool dev_tools,
    const std::string& restore_url, double scroll_x, double scroll_y,
    std::unique_ptr<flutter::MethodResult<EncodableValue>> result) {
  environment_ = environment;
  parent_ = parent;
  // A note's page off the origin loads the entry page instead.
  std::string first = entry;
  if (UnderOrigin(restore_url)) {
    first = restore_url;
    scroll_to_ = std::make_pair(scroll_x, scroll_y);
  }
  Pending pending(std::move(result));
  // One profile per storage id.
  ComPtr<ICoreWebView2Environment10> with_profiles;
  ComPtr<ICoreWebView2ControllerOptions> options;
  if (FAILED(environment->QueryInterface(IID_PPV_ARGS(&with_profiles))) ||
      FAILED(with_profiles->CreateCoreWebView2ControllerOptions(&options))) {
    pending->Error("webview2_missing",
                   "this WebView2 runtime has no profiles; update it");
    return;
  }
  options->put_ProfileName(Wide(storage_id).c_str());
  options->put_IsInPrivateModeEnabled(FALSE);
  if (gpu != nullptr && StartComposed(with_profiles.Get(), options.Get(), gpu,
                                      first, script, dev_tools, pending)) {
    return;
  }
  StartWindowed(with_profiles.Get(), options.Get(), first, script, dev_tools,
                pending);
}

// The page in a texture inside Flutter. False when that can't start here,
// with the reason in the app log.
bool Area::StartComposed(ICoreWebView2Environment10* environment,
                         ICoreWebView2ControllerOptions* options,
                         opencord_web_area::Gpu* gpu, const std::string& first,
                         const std::string& script, bool dev_tools,
                         Pending pending) {
  std::string why;
  capture_ = opencord_web_area::Capture::Start(gpu, &why);
  if (!capture_) {
    plugin_->Log("area " + std::to_string(id_) +
                 " is a window, not a texture: " + why);
    return false;
  }
  ComPtr<ICoreWebView2Environment10> held(environment);
  ComPtr<ICoreWebView2ControllerOptions> held_options(options);
  auto created = Callback<
      ICoreWebView2CreateCoreWebView2CompositionControllerCompletedHandler>(
      [this, alive = std::weak_ptr<void>(alive_), pending, first, script,
       dev_tools, held,
       held_options](HRESULT status,
                     ICoreWebView2CompositionController* made) -> HRESULT {
        if (alive.expired() || closed_ || !plugin_->Has(this)) return S_OK;
        ComPtr<ICoreWebView2Controller> controller;
        if (SUCCEEDED(status) && made != nullptr) {
          status = made->QueryInterface(IID_PPV_ARGS(&controller));
        }
        if (FAILED(status) || !controller) {
          capture_.reset();
          plugin_->Log("area " + std::to_string(id_) +
                       " is a window, not a texture: WebView2 couldn't make "
                       "a composition view (" +
                       std::to_string(static_cast<long>(status)) + ")");
          StartWindowed(held.Get(), held_options.Get(), first, script,
                        dev_tools, pending);
          return S_OK;
        }
        composition_ = made;
        controller_ = controller;
        controller_->get_CoreWebView2(&view_);
        controller_->put_IsVisible(FALSE);
        // Bounds in physical pixels at Flutter's scale, set by SetFrame.
        ComPtr<ICoreWebView2Controller3> scaled;
        if (SUCCEEDED(controller_.As(&scaled))) {
          scaled->put_BoundsMode(COREWEBVIEW2_BOUNDS_MODE_USE_RAW_PIXELS);
          scaled->put_ShouldDetectMonitorScaleChanges(FALSE);
          scale_ = Scale();
          scaled->put_RasterizationScale(scale_);
        }
        composition_->put_RootVisualTarget(capture_->target());
        held.As(&pointer_infos_);
        EventRegistrationToken token;
        composition_->add_CursorChanged(
            Callback<ICoreWebView2CursorChangedEventHandler>(
                [this](ICoreWebView2CompositionController* sender,
                       IUnknown*) -> HRESULT {
                  UINT32 cursor = 0;
                  if (FAILED(sender->get_SystemCursorId(&cursor))) cursor = 0;
                  EncodableMap tell = Args();
                  tell[EncodableValue("name")] =
                      EncodableValue(CursorName(cursor));
                  plugin_->Tell("cursor", std::move(tell));
                  return S_OK;
                })
                .Get(),
            &token);
        Wire(script, dev_tools);
        view_->Navigate(Wide(first).c_str());
        pending->Success(EncodableValue(EncodableMap{
            {EncodableValue("surface"), EncodableValue("texture")},
            {EncodableValue("textureId"),
             EncodableValue(capture_->texture_id())},
        }));
        return S_OK;
      });
  HRESULT asked = environment->CreateCoreWebView2CompositionControllerWithOptions(
      parent_, options, created.Get());
  if (FAILED(asked)) {
    capture_.reset();
    plugin_->Log("area " + std::to_string(id_) +
                 " is a window, not a texture: WebView2 refused a "
                 "composition view (" +
                 std::to_string(static_cast<long>(asked)) + ")");
    return false;
  }
  return true;
}

// The page in a child window of the Flutter view.
void Area::StartWindowed(ICoreWebView2Environment10* environment,
                         ICoreWebView2ControllerOptions* options,
                         const std::string& first, const std::string& script,
                         bool dev_tools, Pending pending) {
  host_ = MakeHost(parent_);
  auto created = Callback<ICoreWebView2CreateCoreWebView2ControllerCompletedHandler>(
      [this, alive = std::weak_ptr<void>(alive_), pending, first, script,
       dev_tools](HRESULT status,
                  ICoreWebView2Controller* controller) -> HRESULT {
        if (alive.expired() || closed_ || !plugin_->Has(this)) return S_OK;
        if (FAILED(status) || controller == nullptr) {
          pending->Error("failed", "WebView2 couldn't make the view");
          return S_OK;
        }
        controller_ = controller;
        controller_->get_CoreWebView2(&view_);
        controller_->put_IsVisible(FALSE);
        Wire(script, dev_tools);
        view_->Navigate(Wide(first).c_str());
        pending->Success();
        return S_OK;
      });
  HRESULT asked = environment->CreateCoreWebView2ControllerWithOptions(
      host_, options, created.Get());
  if (FAILED(asked)) pending->Error("failed", "WebView2 couldn't make the view");
}

void Area::Wire(const std::string& script, bool dev_tools) {
  ComPtr<ICoreWebView2Settings> settings;
  view_->get_Settings(&settings);
  settings->put_AreDevToolsEnabled(dev_tools);
  settings->put_AreDefaultScriptDialogsEnabled(FALSE);
  settings->put_IsStatusBarEnabled(FALSE);
  settings->put_IsZoomControlEnabled(FALSE);
  settings->put_AreHostObjectsAllowed(FALSE);
  settings->put_IsWebMessageEnabled(TRUE);
  ComPtr<ICoreWebView2Settings3> settings3;
  if (SUCCEEDED(settings.As(&settings3))) {
    // The app's shortcuts, and no browser ones (find, print, reload).
    settings3->put_AreBrowserAcceleratorKeysEnabled(FALSE);
  }
  ComPtr<ICoreWebView2Settings4> settings4;
  if (SUCCEEDED(settings.As(&settings4))) {
    settings4->put_IsPasswordAutosaveEnabled(FALSE);
    settings4->put_IsGeneralAutofillEnabled(FALSE);
  }

  // The bridge, and with it the WebRTC lock, before anything of the page,
  // in every frame.
  view_->AddScriptToExecuteOnDocumentCreated(Wide(script).c_str(), nullptr);

  std::wstring filter = std::wstring(kScheme) + L":*";
  view_->AddWebResourceRequestedFilter(filter.c_str(),
                                       COREWEBVIEW2_WEB_RESOURCE_CONTEXT_ALL);
  EventRegistrationToken token;
  view_->add_WebResourceRequested(
      Callback<ICoreWebView2WebResourceRequestedEventHandler>(
          [this](ICoreWebView2*,
                 ICoreWebView2WebResourceRequestedEventArgs* args) -> HRESULT {
            ComPtr<ICoreWebView2WebResourceRequest> request;
            args->get_Request(&request);
            CoString uri;
            request->get_Uri(uri.put());
            ComPtr<ICoreWebView2Deferral> deferral;
            args->GetDeferral(&deferral);
            waiting_.push_back(deferral);
            ComPtr<ICoreWebView2WebResourceRequestedEventArgs> held(args);
            EncodableMap ask = Args();
            ask[EncodableValue("url")] = EncodableValue(uri.narrow());
            // The page's `Range`: Dart answers a piece of a file with it.
            ComPtr<ICoreWebView2HttpRequestHeaders> asked;
            BOOL has_range = FALSE;
            if (SUCCEEDED(request->get_Headers(&asked)) && asked &&
                SUCCEEDED(asked->Contains(L"Range", &has_range)) &&
                has_range) {
              CoString range;
              if (SUCCEEDED(asked->GetHeader(L"Range", range.put())) &&
                  range.value != nullptr) {
                ask[EncodableValue("range")] = EncodableValue(range.narrow());
              }
            }
            plugin_->Ask("fetch", std::move(ask),
                         [this, alive = std::weak_ptr<void>(alive_), held,
                          deferral](const EncodableValue* reply) {
                           if (alive.expired() || closed_) return;
                           Answer(held.Get(), deferral.Get(), reply);
                         });
            return S_OK;
          })
          .Get(),
      &token);

  view_->add_NavigationStarting(
      Callback<ICoreWebView2NavigationStartingEventHandler>(
          [this](ICoreWebView2*,
                 ICoreWebView2NavigationStartingEventArgs* args) -> HRESULT {
            CoString uri;
            args->get_Uri(uri.put());
            std::string url = uri.narrow();
            if (SameOrigin(url)) return S_OK;
            args->put_Cancel(TRUE);
            EncodableMap tell = Args();
            tell[EncodableValue("url")] = EncodableValue(url);
            if (url.rfind("https://", 0) == 0 || url.rfind("http://", 0) == 0) {
              int64_t since = SincePress();
              tell[EncodableValue("sincePressMs")] =
                  since < 0 ? EncodableValue() : EncodableValue(since);
              plugin_->Tell("openLink", std::move(tell));
            } else {
              plugin_->Tell("navigationBlocked", std::move(tell));
            }
            return S_OK;
          })
          .Get(),
      &token);

  // A frame shows the page's own files or a website over https: nothing
  // else, and no document the page writes itself (`srcdoc`), which the
  // content policy has no say over.
  view_->add_FrameNavigationStarting(
      Callback<ICoreWebView2NavigationStartingEventHandler>(
          [this](ICoreWebView2*,
                 ICoreWebView2NavigationStartingEventArgs* args) -> HRESULT {
            CoString uri;
            args->get_Uri(uri.put());
            std::string url = uri.narrow();
            if (!SameOrigin(url) && url.rfind("https://", 0) != 0) {
              args->put_Cancel(TRUE);
            }
            return S_OK;
          })
          .Get(),
      &token);

  view_->add_NewWindowRequested(
      Callback<ICoreWebView2NewWindowRequestedEventHandler>(
          [this](ICoreWebView2*,
                 ICoreWebView2NewWindowRequestedEventArgs* args) -> HRESULT {
            args->put_Handled(TRUE);
            CoString uri;
            args->get_Uri(uri.put());
            std::string url = uri.narrow();
            EncodableMap tell = Args();
            tell[EncodableValue("url")] = EncodableValue(url);
            if (url.rfind("https://", 0) == 0 || url.rfind("http://", 0) == 0) {
              int64_t since = SincePress();
              tell[EncodableValue("sincePressMs")] =
                  since < 0 ? EncodableValue() : EncodableValue(since);
              plugin_->Tell("openLink", std::move(tell));
            } else {
              plugin_->Tell("navigationBlocked", std::move(tell));
            }
            return S_OK;
          })
          .Get(),
      &token);

  // Camera, microphone, clipboard reads, notifications, …: refused.
  view_->add_PermissionRequested(
      Callback<ICoreWebView2PermissionRequestedEventHandler>(
          [](ICoreWebView2*,
             ICoreWebView2PermissionRequestedEventArgs* args) -> HRESULT {
            args->put_State(COREWEBVIEW2_PERMISSION_STATE_DENY);
            return S_OK;
          })
          .Get(),
      &token);

  ComPtr<ICoreWebView2_4> view4;
  if (SUCCEEDED(view_.As(&view4))) {
    view4->add_DownloadStarting(
        Callback<ICoreWebView2DownloadStartingEventHandler>(
            [](ICoreWebView2*,
               ICoreWebView2DownloadStartingEventArgs* args) -> HRESULT {
              args->put_Cancel(TRUE);
              args->put_Handled(TRUE);
              return S_OK;
            })
            .Get(),
        &token);
  }

  view_->add_ScriptDialogOpening(
      Callback<ICoreWebView2ScriptDialogOpeningEventHandler>(
          [this](ICoreWebView2*,
                 ICoreWebView2ScriptDialogOpeningEventArgs* args) -> HRESULT {
            COREWEBVIEW2_SCRIPT_DIALOG_KIND kind;
            args->get_Kind(&kind);
            if (kind == COREWEBVIEW2_SCRIPT_DIALOG_KIND_BEFOREUNLOAD) {
              // Never shown: the page may always be left.
              args->Accept();
              return S_OK;
            }
            const char* name = kind == COREWEBVIEW2_SCRIPT_DIALOG_KIND_ALERT
                                   ? "alert"
                               : kind == COREWEBVIEW2_SCRIPT_DIALOG_KIND_CONFIRM
                                   ? "confirm"
                                   : "prompt";
            CoString message, default_text;
            args->get_Message(message.put());
            args->get_DefaultText(default_text.put());
            ComPtr<ICoreWebView2Deferral> deferral;
            args->GetDeferral(&deferral);
            waiting_.push_back(deferral);
            ComPtr<ICoreWebView2ScriptDialogOpeningEventArgs> held(args);
            EncodableMap ask = Args();
            ask[EncodableValue("kind")] = EncodableValue(name);
            ask[EncodableValue("message")] = EncodableValue(message.narrow());
            ask[EncodableValue("defaultText")] =
                kind == COREWEBVIEW2_SCRIPT_DIALOG_KIND_PROMPT
                    ? EncodableValue(default_text.narrow())
                    : EncodableValue();
            plugin_->Ask(
                "dialog", std::move(ask),
                [this, alive = std::weak_ptr<void>(alive_), held,
                 deferral](const EncodableValue* reply) {
                  if (alive.expired() || closed_) return;
                  const auto* map =
                      reply ? std::get_if<EncodableMap>(reply) : nullptr;
                  if (map != nullptr && BoolOf(*map, "ok")) {
                    std::string text = StringOf(*map, "text");
                    held->put_ResultText(Wide(text).c_str());
                    held->Accept();
                  }
                  for (auto it = waiting_.begin(); it != waiting_.end(); ++it) {
                    if (it->Get() == deferral.Get()) {
                      waiting_.erase(it);
                      break;
                    }
                  }
                  deferral->Complete();
                });
            return S_OK;
          })
          .Get(),
      &token);

  view_->add_NavigationCompleted(
      Callback<ICoreWebView2NavigationCompletedEventHandler>(
          [this](ICoreWebView2*,
                 ICoreWebView2NavigationCompletedEventArgs* args) -> HRESULT {
            BOOL ok = FALSE;
            args->get_IsSuccess(&ok);
            if (ok) {
              if (scroll_to_) {
                // A page loaded from a note goes back to where it was.
                std::wstring scroll =
                    L"window.scrollTo(" + std::to_wstring(scroll_to_->first) +
                    L", " + std::to_wstring(scroll_to_->second) + L");";
                scroll_to_.reset();
                view_->ExecuteScript(scroll.c_str(), nullptr);
              }
              plugin_->Tell("loaded", Args());
              return S_OK;
            }
            COREWEBVIEW2_WEB_ERROR_STATUS status;
            args->get_WebErrorStatus(&status);
            // A navigation this area cancelled isn't a failure of the page.
            if (status == COREWEBVIEW2_WEB_ERROR_STATUS_OPERATION_CANCELED) {
              return S_OK;
            }
            EncodableMap tell = Args();
            tell[EncodableValue("message")] =
                EncodableValue("the page couldn't load (" +
                               std::to_string(static_cast<int>(status)) + ")");
            plugin_->Tell("loadFailed", std::move(tell));
            return S_OK;
          })
          .Get(),
      &token);

  view_->add_ProcessFailed(
      Callback<ICoreWebView2ProcessFailedEventHandler>(
          [this](ICoreWebView2*,
                 ICoreWebView2ProcessFailedEventArgs*) -> HRESULT {
            plugin_->Tell("processGone", Args());
            return S_OK;
          })
          .Get(),
      &token);

  view_->add_WebMessageReceived(
      Callback<ICoreWebView2WebMessageReceivedEventHandler>(
          [this](ICoreWebView2*,
                 ICoreWebView2WebMessageReceivedEventArgs* args) -> HRESULT {
            CoString source;
            args->get_Source(source.put());
            if (!SameOrigin(source.narrow())) return S_OK;
            CoString text;
            if (FAILED(args->TryGetWebMessageAsString(text.put()))) return S_OK;
            EncodableMap tell = Args();
            tell[EncodableValue("json")] = EncodableValue(text.narrow());
            int64_t since = SincePress();
            tell[EncodableValue("sincePressMs")] =
                since < 0 ? EncodableValue() : EncodableValue(since);
            plugin_->Tell("message", std::move(tell));
            return S_OK;
          })
          .Get(),
      &token);

  controller_->add_AcceleratorKeyPressed(
      Callback<ICoreWebView2AcceleratorKeyPressedEventHandler>(
          [this](ICoreWebView2Controller*,
                 ICoreWebView2AcceleratorKeyPressedEventArgs* args) -> HRESULT {
            COREWEBVIEW2_KEY_EVENT_KIND kind;
            args->get_KeyEventKind(&kind);
            if (kind != COREWEBVIEW2_KEY_EVENT_KIND_KEY_DOWN &&
                kind != COREWEBVIEW2_KEY_EVENT_KIND_SYSTEM_KEY_DOWN) {
              return S_OK;
            }
            last_press_ = std::chrono::steady_clock::now();
            UINT key = 0;
            args->get_VirtualKey(&key);
            int64_t logical = LogicalKey(key);
            if (logical == 0) return S_OK;
            bool control = GetKeyState(VK_CONTROL) & 0x8000;
            bool shift = GetKeyState(VK_SHIFT) & 0x8000;
            bool alt = GetKeyState(VK_MENU) & 0x8000;
            bool meta = (GetKeyState(VK_LWIN) | GetKeyState(VK_RWIN)) & 0x8000;
            for (size_t i = 0; i < shortcuts_.size(); i++) {
              const Shortcut& s = shortcuts_[i];
              if (s.key == logical && s.control == control &&
                  s.shift == shift && s.alt == alt && s.meta == meta) {
                // The app's, not the page's.
                args->put_Handled(TRUE);
                EncodableMap tell = Args();
                tell[EncodableValue("index")] =
                    EncodableValue(static_cast<int64_t>(i));
                plugin_->Tell("shortcut", std::move(tell));
                break;
              }
            }
            return S_OK;
          })
          .Get(),
      &token);

  controller_->add_GotFocus(
      Callback<ICoreWebView2FocusChangedEventHandler>(
          [this](ICoreWebView2Controller*, IUnknown*) -> HRESULT {
            focused_ = true;
            EncodableMap tell = Args();
            tell[EncodableValue("focused")] = EncodableValue(true);
            plugin_->Tell("focus", std::move(tell));
            return S_OK;
          })
          .Get(),
      &token);
  controller_->add_LostFocus(
      Callback<ICoreWebView2FocusChangedEventHandler>(
          [this](ICoreWebView2Controller*, IUnknown*) -> HRESULT {
            focused_ = false;
            EncodableMap tell = Args();
            tell[EncodableValue("focused")] = EncodableValue(false);
            plugin_->Tell("focus", std::move(tell));
            return S_OK;
          })
          .Get(),
      &token);
}

void Area::Answer(ICoreWebView2WebResourceRequestedEventArgs* args,
                  ICoreWebView2Deferral* deferral, const EncodableValue* reply) {
  for (auto it = waiting_.begin(); it != waiting_.end(); ++it) {
    if (it->Get() == deferral) {
      waiting_.erase(it);
      break;
    }
  }
  const auto* map = reply ? std::get_if<EncodableMap>(reply) : nullptr;
  int status = map ? static_cast<int>(IntOf(*map, "status", 500)) : 500;
  std::wstring headers;
  if (map != nullptr) {
    const EncodableValue* given = Find(*map, "headers");
    const auto* entries = given ? std::get_if<EncodableMap>(given) : nullptr;
    if (entries != nullptr) {
      for (const auto& [name, value] : *entries) {
        const auto* n = std::get_if<std::string>(&name);
        const auto* v = std::get_if<std::string>(&value);
        if (n && v) headers += Wide(*n) + L": " + Wide(*v) + L"\r\n";
      }
    }
  }
  ComPtr<IStream> stream;
  if (map != nullptr) {
    std::string file = StringOf(*map, "file");
    const EncodableValue* body = Find(*map, "body");
    const auto* bytes = body ? std::get_if<std::vector<uint8_t>>(body) : nullptr;
    if (!file.empty()) {
      // Streamed from disk: a big file never sits in memory whole.
      if (FAILED(SHCreateStreamOnFileEx(Wide(file).c_str(),
                                        STGM_READ | STGM_SHARE_DENY_WRITE,
                                        FILE_ATTRIBUTE_NORMAL, FALSE, nullptr,
                                        &stream))) {
        status = 404;
      } else if (IntOf(*map, "offset", -1) >= 0) {
        // A piece: WebView2 reads the stream to its end and keeps what the
        // page hasn't taken, so only the piece is read and sent (at most
        // 8 MB, Dart's rule).
        LARGE_INTEGER at;
        at.QuadPart = IntOf(*map, "offset", 0);
        std::vector<uint8_t> piece(
            static_cast<size_t>(IntOf(*map, "length", 0)));
        ULONG got = 0;
        HRESULT read = stream->Seek(at, STREAM_SEEK_SET, nullptr);
        if (SUCCEEDED(read) && !piece.empty()) {
          read = stream->Read(piece.data(), static_cast<ULONG>(piece.size()),
                              &got);
        }
        stream.Reset();
        if (FAILED(read)) {
          status = 404;
        } else {
          stream.Attach(SHCreateMemStream(piece.data(), got));
        }
      }
    } else if (bytes != nullptr) {
      stream.Attach(SHCreateMemStream(bytes->data(),
                                      static_cast<UINT>(bytes->size())));
    }
  }
  ComPtr<ICoreWebView2WebResourceResponse> response;
  const wchar_t* reason = status == 200   ? L"OK"
                         : status == 206 ? L"Partial Content"
                         : status == 416 ? L"Range Not Satisfiable"
                                         : L"";
  environment_->CreateWebResourceResponse(stream.Get(), status, reason,
                                          headers.c_str(), &response);
  args->put_Response(response.Get());
  deferral->Complete();
}

// Off, the host takes no input: Windows gives the pointer over a disabled
// child window to its parent, the Flutter view. The keyboard goes back there
// too, and an earlier press stops counting as one in the page.
void Area::SetInteractive(bool interactive) {
  if (interactive_ && !interactive) {
    GiveBackKeys();
    last_press_.reset();
    // A passive page isn't told that a touchpad's scroll ended (Pointer).
    pan_rest_x_ = pan_rest_y_ = 0;
  }
  interactive_ = interactive;
  if (host_ != nullptr) EnableWindow(host_, interactive ? TRUE : FALSE);
}

// Cuts the host, and the view in it, to `frame` (in the host's pixels) with
// its top and bottom corners rounded; two radii of 0 take the cut away.
void Area::RoundCorners(const RECT& frame, LONG top, LONG bottom) {
  if (top <= 0 && bottom <= 0) {
    SetWindowRgn(host_, nullptr, TRUE);
    return;
  }
  // One half of the frame, from `from` to `to`, with the corners it holds.
  // A region's right and bottom edges are outside it, hence the extra pixel.
  auto half = [&frame](LONG radius, LONG from, LONG to) {
    HRGN shape =
        radius > 0
            ? CreateRoundRectRgn(frame.left, frame.top, frame.right + 1,
                                 frame.bottom + 1, 2 * radius, 2 * radius)
            : CreateRectRgn(frame.left, frame.top, frame.right, frame.bottom);
    HRGN part = CreateRectRgn(frame.left, from, frame.right, to);
    CombineRgn(shape, shape, part, RGN_AND);
    DeleteObject(part);
    return shape;
  };
  LONG middle = (frame.top + frame.bottom) / 2;
  HRGN region = half(top, frame.top, middle);
  HRGN lower = half(bottom, middle, frame.bottom);
  CombineRgn(region, region, lower, RGN_OR);
  DeleteObject(lower);
  // The window owns the region from here.
  if (SetWindowRgn(host_, region, TRUE) == 0) DeleteObject(region);
}

void Area::SetFrame(double x, double y, double width, double height,
                    double clip_x, double clip_y, double clip_width,
                    double clip_height, bool visible, double top_radius,
                    double bottom_radius, bool interactive) {
  if (!controller_) return;
  double scale = Scale();
  auto px = [scale](double v) { return static_cast<LONG>(v * scale); };
  RECT frame{px(x), px(y), px(x + width), px(y + height)};
  RECT clip{px(clip_x), px(clip_y), px(clip_x + clip_width),
            px(clip_y + clip_height)};
  RECT shown{};
  bool any = IntersectRect(&shown, &frame, &clip) != FALSE;
  if (!any) shown = RECT{frame.left, frame.top, frame.left + 1, frame.top + 1};
  shown_ = shown;
  if (!(visible && any)) GiveBackKeys();
  if (capture_) {
    // Flutter clips and rounds the texture itself.
    SetComposedFrame(frame, scale, visible, interactive);
    return;
  }
  if (host_ == nullptr) return;
  SetWindowPos(host_, HWND_TOP, shown.left, shown.top,
               shown.right - shown.left, shown.bottom - shown.top,
               SWP_NOACTIVATE | (visible && any ? SWP_SHOWWINDOW : SWP_HIDEWINDOW));
  // The page keeps its whole size, placed so the clip shows its part.
  controller_->put_Bounds(RECT{frame.left - shown.left, frame.top - shown.top,
                               frame.right - shown.left,
                               frame.bottom - shown.top});
  controller_->put_IsVisible(visible && any);
  SetInteractive(interactive);
  RoundCorners(RECT{frame.left - shown.left, frame.top - shown.top,
                    frame.right - shown.left, frame.bottom - shown.top},
               px(top_radius), px(bottom_radius));
}

// Drawn in a texture: the page keeps its whole size, and its bounds say
// where it is in the Flutter view, for its popups and the keyboard's
// candidate window.
void Area::SetComposedFrame(const RECT& frame, double scale, bool visible,
                            bool interactive) {
  LONG width = frame.right - frame.left;
  LONG height = frame.bottom - frame.top;
  if (width < 1) width = 1;
  if (height < 1) height = 1;
  ComPtr<ICoreWebView2Controller3> scaled;
  if (scale != scale_ && SUCCEEDED(controller_.As(&scaled))) {
    scale_ = scale;
    scaled->put_RasterizationScale(scale);
  }
  capture_->Resize(width, height);
  controller_->put_Bounds(RECT{frame.left, frame.top, frame.left + width,
                               frame.top + height});
  controller_->put_IsVisible(visible);
  SetInteractive(interactive);
}

// A press the page takes: it counts for `sincePressMs`, and the page gets
// the keyboard first, so the press can focus what it lands on.
void Area::PressedHere() {
  last_press_ = std::chrono::steady_clock::now();
  controller_->MoveFocus(COREWEBVIEW2_MOVE_FOCUS_REASON_PROGRAMMATIC);
}

void Area::Pointer(const EncodableMap& event) {
  // A passive page takes no input, whatever arrives.
  if (!composition_ || !interactive_) return;
  double scale = Scale();
  // Where in the page, in its physical pixels.
  POINT point{static_cast<LONG>(DoubleOf(event, "x") * scale),
              static_cast<LONG>(DoubleOf(event, "y") * scale)};
  std::string kind = StringOf(event, "kind");
  std::string phase = StringOf(event, "phase");
  if (kind == "mouse") {
    Mouse(phase, point, IntOf(event, "buttons", 0), DoubleOf(event, "dx"),
          DoubleOf(event, "dy"));
  } else if (kind == "touch" || kind == "pen") {
    Touch(kind == "pen", phase, IntOf(event, "pointer", 0), point);
  }
}

void Area::Mouse(const std::string& phase, POINT point, int64_t buttons,
                 double dx, double dy) {
  if (phase == "leave") {
    composition_->SendMouseInput(COREWEBVIEW2_MOUSE_EVENT_KIND_LEAVE,
                                 COREWEBVIEW2_MOUSE_EVENT_VIRTUAL_KEYS_NONE, 0,
                                 POINT{0, 0});
    return;
  }
  if (phase == "scroll") {
    double per_pixel = WheelPerPixel();
    // Down the page is a negative wheel, right a positive one.
    if (dy != 0) {
      composition_->SendMouseInput(
          COREWEBVIEW2_MOUSE_EVENT_KIND_WHEEL, KeysOf(buttons_),
          static_cast<UINT32>(static_cast<INT32>(-dy * per_pixel)), point);
    }
    if (dx != 0) {
      composition_->SendMouseInput(
          COREWEBVIEW2_MOUSE_EVENT_KIND_HORIZONTAL_WHEEL, KeysOf(buttons_),
          static_cast<UINT32>(static_cast<INT32>(dx * per_pixel)), point);
    }
    return;
  }
  if (phase == "pan") {
    // Two fingers on a touchpad: wheel units too, which are whole numbers,
    // so what is left of each small move waits for the next one.
    auto whole = [](double* rest, double units) {
      *rest += units;
      const double sent = std::trunc(*rest);
      *rest -= sent;
      return static_cast<INT32>(sent);
    };
    const INT32 down = whole(&pan_rest_y_, -dy * WheelPerPixel());
    const INT32 right =
        whole(&pan_rest_x_, dx * WheelPerPixel(SPI_GETWHEELSCROLLCHARS));
    if (down != 0) {
      composition_->SendMouseInput(COREWEBVIEW2_MOUSE_EVENT_KIND_WHEEL,
                                   KeysOf(buttons_),
                                   static_cast<UINT32>(down), point);
    }
    if (right != 0) {
      composition_->SendMouseInput(
          COREWEBVIEW2_MOUSE_EVENT_KIND_HORIZONTAL_WHEEL, KeysOf(buttons_),
          static_cast<UINT32>(right), point);
    }
    return;
  }
  if (phase == "panEnd") {
    pan_rest_x_ = pan_rest_y_ = 0;
    return;
  }
  if (phase == "cancel") buttons = 0;
  if (phase == "hover" || phase == "move") {
    composition_->SendMouseInput(COREWEBVIEW2_MOUSE_EVENT_KIND_MOVE,
                                 KeysOf(buttons_), 0, point);
  }
  int64_t pressed = buttons & ~buttons_;
  int64_t released = buttons_ & ~buttons;
  if (pressed != 0) PressedHere();
  for (const MouseButton& button : kMouseButtons) {
    if (pressed & button.bit) {
      buttons_ |= button.bit;
      composition_->SendMouseInput(button.down, KeysOf(buttons_), 0, point);
    }
    if (released & button.bit) {
      buttons_ &= ~button.bit;
      composition_->SendMouseInput(button.up, KeysOf(buttons_), 0, point);
    }
  }
}

// Touch and pen, as the webview_windows package sends them.
void Area::Touch(bool pen, const std::string& phase, int64_t pointer,
                 POINT point) {
  COREWEBVIEW2_POINTER_EVENT_KIND kind = COREWEBVIEW2_POINTER_EVENT_KIND_UPDATE;
  UINT32 flags = POINTER_FLAG_NONE;
  if (phase == "down") {
    kind = COREWEBVIEW2_POINTER_EVENT_KIND_DOWN;
    flags = POINTER_FLAG_DOWN | POINTER_FLAG_INRANGE | POINTER_FLAG_INCONTACT;
    if (!primary_) primary_ = pointer;
  } else if (phase == "move") {
    kind = COREWEBVIEW2_POINTER_EVENT_KIND_UPDATE;
    flags = POINTER_FLAG_UPDATE | POINTER_FLAG_INRANGE | POINTER_FLAG_INCONTACT;
  } else if (phase == "hover") {
    kind = COREWEBVIEW2_POINTER_EVENT_KIND_UPDATE;
    flags = POINTER_FLAG_UPDATE | POINTER_FLAG_INRANGE;
  } else if (phase == "up") {
    kind = COREWEBVIEW2_POINTER_EVENT_KIND_UP;
    flags = POINTER_FLAG_UP;
  } else if (phase == "cancel") {
    kind = COREWEBVIEW2_POINTER_EVENT_KIND_UP;
    flags = POINTER_FLAG_UP | POINTER_FLAG_CANCELED;
  } else if (phase == "leave") {
    kind = COREWEBVIEW2_POINTER_EVENT_KIND_LEAVE;
  } else {
    return;
  }
  // The first finger down is the one a tap clicks with.
  if (primary_ == pointer) flags |= POINTER_FLAG_PRIMARY;
  if (phase == "up" || phase == "cancel" || phase == "leave") {
    if (primary_ == pointer) primary_.reset();
  }
  ComPtr<ICoreWebView2PointerInfo> info;
  if (!pointer_infos_ ||
      FAILED(pointer_infos_->CreateCoreWebView2PointerInfo(&info))) {
    return;
  }
  info->put_PointerKind(pen ? PT_PEN : PT_TOUCH);
  info->put_PointerId(static_cast<UINT32>(pointer));
  info->put_PointerFlags(flags);
  info->put_PixelLocation(point);
  info->put_PixelLocationRaw(point);
  if (pen) {
    info->put_PenFlags(PEN_FLAG_NONE);
    info->put_PenMask(PEN_MASK_NONE);
  } else {
    RECT contact{point.x - 2, point.y - 2, point.x + 2, point.y + 2};
    info->put_TouchFlags(TOUCH_FLAG_NONE);
    info->put_TouchMask(TOUCH_MASK_CONTACTAREA);
    info->put_TouchContact(contact);
    info->put_TouchContactRaw(contact);
  }
  if (phase == "down") PressedHere();
  composition_->SendPointerInput(kind, info.Get());
}

// In a texture the page has no window of its own, so the app's drop target
// (desktop_drop's, on the Flutter view) gets every drop; WebArea hands over
// those that landed on the page, uncovered. The drag reaches the page only
// as it ends: entered, moved over and dropped at once.
void Area::Drop(double x, double y, const std::vector<std::string>& paths) {
  if (!composition_ || !interactive_ || paths.empty()) return;
  ComPtr<ICoreWebView2CompositionController3> drops;
  if (FAILED(composition_.As(&drops))) {
    plugin_->Log("area " + std::to_string(id_) +
                 ": this WebView2 runtime takes no dropped files");
    return;
  }
  std::vector<PIDLIST_ABSOLUTE> owned;
  for (const std::string& path : paths) {
    PIDLIST_ABSOLUTE item = ILCreateFromPathW(Wide(path).c_str());
    if (item != nullptr) owned.push_back(item);
  }
  std::vector<PCIDLIST_ABSOLUTE> items(owned.begin(), owned.end());
  ComPtr<IShellItemArray> files;
  ComPtr<IDataObject> data;
  HRESULT status =
      items.empty() ? E_INVALIDARG
                    : SHCreateShellItemArrayFromIDLists(
                          static_cast<UINT>(items.size()), items.data(), &files);
  if (SUCCEEDED(status)) {
    status = files->BindToHandler(nullptr, BHID_DataObject, IID_PPV_ARGS(&data));
  }
  for (PIDLIST_ABSOLUTE item : owned) ILFree(item);
  if (FAILED(status)) {
    plugin_->Log("area " + std::to_string(id_) +
                 ": the dropped files couldn't be handed over (" +
                 std::to_string(static_cast<long>(status)) + ")");
    return;
  }
  double scale = Scale();
  POINT at{static_cast<LONG>(x * scale), static_cast<LONG>(y * scale)};
  auto failed = [this](const char* step, HRESULT result) {
    if (FAILED(result)) {
      plugin_->Log("area " + std::to_string(id_) + ": the drop's " + step +
                   " failed (" + std::to_string(static_cast<long>(result)) +
                   ")");
    }
    return FAILED(result);
  };
  DWORD effect = DROPEFFECT_COPY;
  if (failed("DragEnter",
             drops->DragEnter(data.Get(), MK_LBUTTON, at, &effect))) {
    return;
  }
  effect = DROPEFFECT_COPY;
  if (failed("DragOver", drops->DragOver(MK_LBUTTON, at, &effect))) {
    drops->DragLeave();
    return;
  }
  // DragOver's immediate answer isn't the page's: it read "none" even for a
  // page whose dragover takes the files (preventDefault). So drop always; the
  // page's own drop handler decides.
  effect = DROPEFFECT_COPY;
  failed("Drop", drops->Drop(data.Get(), 0, at, &effect));
}

void Area::Post(const std::string& json) {
  if (!view_) return;
  // `json` is JSON from the app, and JSON is a JavaScript expression.
  std::wstring script =
      L"window.__opencordReceive && window.__opencordReceive(" + Wide(json) +
      L");";
  view_->ExecuteScript(script.c_str(), nullptr);
}

void Area::Reload() {
  if (view_) view_->Reload();
}

void Area::Focus() {
  if (controller_) {
    controller_->MoveFocus(COREWEBVIEW2_MOVE_FOCUS_REASON_PROGRAMMATIC);
  }
}

void Area::Snapshot(
    std::unique_ptr<flutter::MethodResult<EncodableValue>> result) {
  if (!view_) {
    result->Success(EncodableValue());
    return;
  }
  if (capture_) {
    // The last frame captured, hidden or not: rows as Linux sends them.
    std::vector<uint8_t> bytes;
    int width = 0, height = 0, stride = 0;
    if (!capture_->ReadPixels(&bytes, &width, &height, &stride)) {
      result->Success(EncodableValue());
      return;
    }
    result->Success(EncodableValue(EncodableMap{
        {EncodableValue("bgra"), EncodableValue(std::move(bytes))},
        {EncodableValue("width"), EncodableValue(width)},
        {EncodableValue("height"), EncodableValue(height)},
        {EncodableValue("stride"), EncodableValue(stride)},
    }));
    return;
  }
  ComPtr<IStream> stream;
  CreateStreamOnHGlobal(nullptr, TRUE, &stream);
  shots_.push_back(std::move(result));
  flutter::MethodResult<EncodableValue>* shot = shots_.back().get();
  view_->CapturePreview(
      COREWEBVIEW2_CAPTURE_PREVIEW_IMAGE_FORMAT_PNG, stream.Get(),
      Callback<ICoreWebView2CapturePreviewCompletedHandler>(
          [this, alive = std::weak_ptr<void>(alive_), stream,
           shot](HRESULT status) -> HRESULT {
            if (alive.expired() || closed_) return S_OK;
            for (auto it = shots_.begin(); it != shots_.end(); ++it) {
              if (it->get() != shot) continue;
              std::unique_ptr<flutter::MethodResult<EncodableValue>> owned =
                  std::move(*it);
              shots_.erase(it);
              STATSTG info{};
              if (FAILED(status) || FAILED(stream->Stat(&info, STATFLAG_NONAME))) {
                owned->Success(EncodableValue());
                return S_OK;
              }
              std::vector<uint8_t> png(
                  static_cast<size_t>(info.cbSize.QuadPart));
              LARGE_INTEGER start{};
              stream->Seek(start, STREAM_SEEK_SET, nullptr);
              ULONG read = 0;
              stream->Read(png.data(), static_cast<ULONG>(png.size()), &read);
              png.resize(read);
              owned->Success(EncodableValue(png));
              return S_OK;
            }
            return S_OK;
          })
          .Get());
}

// The page's address, and what the note's script read. WebView2 has no
// world of its own for a script, and ExecuteScript doesn't wait for a
// promise; DevTools' Runtime.evaluate does, and its answer goes to Dart as
// it is. Until it answers there's no note (Dart waits 400 ms at most).
void Area::TakeNote(
    const std::string& script, int64_t wait_ms,
    std::unique_ptr<flutter::MethodResult<EncodableValue>> result) {
  if (!view_) {
    result->Success(EncodableValue());
    return;
  }
  CoString source;
  view_->get_Source(source.put());
  std::string url = source.value != nullptr ? source.narrow() : std::string();
  // A page paused by its own dialog never answers: its entry waits until
  // the area goes. Dart stops waiting after 400 ms, and a note is asked
  // only as the page goes hidden or is offloaded, so these are a handful
  // per stuck page, freed with it.
  notes_.push_back(std::move(result));
  flutter::MethodResult<EncodableValue>* note = notes_.back().get();
  auto answer = [this, note, url](const EncodableValue& cdp) {
    for (auto it = notes_.begin(); it != notes_.end(); ++it) {
      if (it->get() != note) continue;
      std::unique_ptr<flutter::MethodResult<EncodableValue>> owned =
          std::move(*it);
      notes_.erase(it);
      owned->Success(EncodableValue(EncodableMap{
          {EncodableValue("state"), EncodableValue()},
          {EncodableValue("url"),
           url.empty() ? EncodableValue() : EncodableValue(url)},
          {EncodableValue("cdp"), cdp},
      }));
      return;
    }
  };
  std::string expression =
      "(async (wait) => {" + script + "})(" + std::to_string(wait_ms) + ")";
  std::string params = "{\"expression\":" + JsonString(expression) +
                       ",\"awaitPromise\":true,\"returnByValue\":true}";
  HRESULT asked = view_->CallDevToolsProtocolMethod(
      L"Runtime.evaluate", Wide(params).c_str(),
      Callback<ICoreWebView2CallDevToolsProtocolMethodCompletedHandler>(
          [this, alive = std::weak_ptr<void>(alive_), answer](
              HRESULT status, LPCWSTR json) -> HRESULT {
            if (alive.expired() || closed_) return S_OK;
            answer(SUCCEEDED(status) && json != nullptr
                       ? EncodableValue(Narrow(json))
                       : EncodableValue());
            return S_OK;
          })
          .Get());
  if (FAILED(asked)) answer(EncodableValue());
}

// --- Plugin ----------------------------------------------------------------

Plugin::Plugin(flutter::PluginRegistrarWindows* registrar)
    : registrar_(registrar) {
  channel_ = std::make_unique<flutter::MethodChannel<EncodableValue>>(
      registrar->messenger(), kChannel,
      &flutter::StandardMethodCodec::GetInstance());
  channel_->SetMethodCallHandler([this](const auto& call, auto result) {
    Handle(call, std::move(result));
  });
  presses().on_press = [this](POINT point) {
    for (auto& [id, area] : areas_) area->Pressed(point);
  };
}

// The mouse hook, only while there is a page to press on: every mouse
// event on the whole computer waits for it.
void Plugin::WatchPresses() {
  HHOOK& hook = presses().mouse;
  if (!areas_.empty() && hook == nullptr) {
    hook =
        SetWindowsHookEx(WH_MOUSE_LL, MouseHook, GetModuleHandle(nullptr), 0);
  } else if (areas_.empty() && hook != nullptr) {
    UnhookWindowsHookEx(hook);
    hook = nullptr;
  }
}

// The texture pipeline, started on the first page; null when this machine
// can't capture, which the app log says once.
opencord_web_area::Gpu* Plugin::TextureGpu() {
  if (gpu_tried_) return gpu_.get();
  gpu_tried_ = true;
  ComPtr<IDXGIAdapter> adapter;
  if (registrar_->GetView() != nullptr) {
    // Ours to release.
    adapter.Attach(registrar_->GetView()->GetGraphicsAdapter());
  }
  std::string why;
  gpu_ = opencord_web_area::Gpu::Start(registrar_->texture_registrar(),
                                       adapter.Get(), &why);
  if (gpu_) {
    DXGI_ADAPTER_DESC described{};
    adapter->GetDesc(&described);
    Log("pages are drawn inside Flutter, on " +
        Narrow(described.Description));
  } else {
    Log("pages are drawn in windows: " + why);
  }
  return gpu_.get();
}

Plugin::~Plugin() {
  if (presses().mouse != nullptr) UnhookWindowsHookEx(presses().mouse);
  presses().mouse = nullptr;
  presses().on_press = nullptr;
  areas_.clear();
}

void Plugin::Create(
    const EncodableMap& args,
    std::unique_ptr<flutter::MethodResult<EncodableValue>> result) {
  int64_t id = IntOf(args, "area", -1);
  std::string storage_id = StringOf(args, "storageId");
  std::string root = StringOf(args, "storageRoot");
  std::string origin = StringOf(args, "origin");
  std::string entry = StringOf(args, "entryUrl");
  std::string script = StringOf(args, "initScript");
  bool dev_tools = BoolOf(args, "devTools");
  // A note to load the page from: Windows keeps its address and scroll.
  std::string restore_url = StringOf(args, "restoreUrl");
  double scroll_x = DoubleOf(args, "restoreScrollX");
  double scroll_y = DoubleOf(args, "restoreScrollY");
  if (areas_.count(id) != 0 || !SafeId(storage_id) || root.empty() ||
      origin.empty() || entry.empty()) {
    result->Error("failed", "bad arguments");
    return;
  }
  CoString version;
  if (FAILED(GetAvailableCoreWebView2BrowserVersionString(nullptr,
                                                          version.put())) ||
      version.value == nullptr) {
    result->Error("webview2_missing", "the WebView2 runtime isn't installed");
    return;
  }
  HWND parent = ViewWindow();
  if (parent == nullptr) {
    result->Error("failed", "no Flutter view");
    return;
  }
  auto area = std::make_unique<Area>(this, id, origin);
  Area* raw = area.get();
  areas_[id] = std::move(area);
  WatchPresses();
  std::shared_ptr<flutter::MethodResult<EncodableValue>> pending(
      std::move(result));
  auto start = [this, raw, id, parent, storage_id, entry, script, dev_tools,
                restore_url, scroll_x, scroll_y, pending]() {
    if (!Has(raw)) {
      pending->Error("failed", "the area was disposed");
      return;
    }
    if (!environment_) {
      areas_.erase(id);
      WatchPresses();
      pending->Error(environment_error_ == HRESULT_FROM_WIN32(ERROR_FILE_NOT_FOUND)
                         ? "webview2_missing"
                         : "failed",
                     "WebView2 couldn't start");
      return;
    }
    // A unique_ptr shim over the shared result.
    auto forward = std::make_unique<flutter::MethodResultFunctions<EncodableValue>>(
        [pending](const EncodableValue* value) {
          pending->Success(value ? *value : EncodableValue());
        },
        [this, id, pending](const std::string& code, const std::string& message,
                            const EncodableValue*) {
          areas_.erase(id);
          WatchPresses();
          pending->Error(code, message);
        },
        [pending]() { pending->NotImplemented(); });
    raw->Start(environment_.Get(), parent, TextureGpu(), storage_id, entry,
               script, dev_tools, restore_url, scroll_x, scroll_y,
               std::move(forward));
  };
  std::vector<Shortcut> shortcuts = ShortcutsOf(args);
  raw->SetShortcuts(shortcuts);
  if (environment_) {
    start();
    return;
  }
  waiting_for_environment_.push_back(start);
  if (making_environment_) return;
  making_environment_ = true;
  environment_folder_ =
      (std::filesystem::path(Wide(root)) / L"webview2").wstring();
  auto options = Microsoft::WRL::Make<CoreWebView2EnvironmentOptions>();
  options->put_AdditionalBrowserArguments(kBrowserArguments);
  ComPtr<ICoreWebView2EnvironmentOptions4> options4;
  if (SUCCEEDED(options.As(&options4))) {
    auto scheme =
        Microsoft::WRL::Make<CoreWebView2CustomSchemeRegistration>(kScheme);
    scheme->put_TreatAsSecure(TRUE);
    scheme->put_HasAuthorityComponent(TRUE);
    ICoreWebView2CustomSchemeRegistration* schemes[] = {scheme.Get()};
    options4->SetCustomSchemeRegistrations(1, schemes);
  }
  HRESULT started = CreateCoreWebView2EnvironmentWithOptions(
      nullptr, environment_folder_.c_str(), options.Get(),
      Callback<ICoreWebView2CreateCoreWebView2EnvironmentCompletedHandler>(
          [this](HRESULT status, ICoreWebView2Environment* environment)
              -> HRESULT {
            making_environment_ = false;
            environment_error_ = status;
            if (SUCCEEDED(status)) environment_ = environment;
            std::vector<std::function<void()>> waiting;
            waiting.swap(waiting_for_environment_);
            for (auto& start : waiting) start();
            return S_OK;
          })
          .Get());
  if (FAILED(started)) {
    making_environment_ = false;
    environment_error_ = started;
    std::vector<std::function<void()>> waiting;
    waiting.swap(waiting_for_environment_);
    for (auto& go : waiting) go();
  }
}

void Plugin::Handle(
    const flutter::MethodCall<EncodableValue>& call,
    std::unique_ptr<flutter::MethodResult<EncodableValue>> result) {
  const auto* args = std::get_if<EncodableMap>(call.arguments());
  static const EncodableMap kEmpty;
  const EncodableMap& map = args ? *args : kEmpty;
  const std::string& method = call.method_name();
  if (method == "create") {
    Create(map, std::move(result));
    return;
  }
  if (method == "storageSize" || method == "clearStorage") {
    std::string id = StringOf(map, "storageId");
    std::string root = StringOf(map, "storageRoot");
    if (!SafeId(id) || root.empty()) {
      result->Error("failed", "bad storage id");
      return;
    }
    // A profile's folder in the environment's user data.
    std::filesystem::path folder = std::filesystem::path(Wide(root)) /
                                   L"webview2" / L"EBWebView" / Wide(id);
    if (method == "storageSize") {
      result->Success(EncodableValue(FolderSize(folder)));
    } else {
      std::error_code error;
      std::filesystem::remove_all(folder, error);
      if (error) {
        result->Error("failed", error.message());
      } else {
        result->Success();
      }
    }
    return;
  }
  int64_t id = IntOf(map, "area", -1);
  auto found = areas_.find(id);
  if (method == "dispose") {
    if (found != areas_.end()) areas_.erase(found);
    WatchPresses();
    result->Success();
    return;
  }
  if (found == areas_.end()) {
    result->Error("no_area", method);
    return;
  }
  Area* area = found->second.get();
  if (method == "setFrame") {
    double x = DoubleOf(map, "x"), y = DoubleOf(map, "y");
    double width = DoubleOf(map, "width"), height = DoubleOf(map, "height");
    // The clip is optional: without it the whole frame shows.
    const EncodableValue* clip_width = Find(map, "clipWidth");
    bool clipped = clip_width != nullptr && !clip_width->IsNull();
    area->SetFrame(x, y, width, height, clipped ? DoubleOf(map, "clipX") : x,
                   clipped ? DoubleOf(map, "clipY") : y,
                   clipped ? DoubleOf(map, "clipWidth") : width,
                   clipped ? DoubleOf(map, "clipHeight") : height,
                   BoolOf(map, "visible"), DoubleOf(map, "topRadius"),
                   DoubleOf(map, "bottomRadius"),
                   BoolOf(map, "interactive"));
    result->Success();
  } else if (method == "post") {
    area->Post(StringOf(map, "json"));
    result->Success();
  } else if (method == "reload") {
    area->Reload();
    result->Success();
  } else if (method == "focus") {
    area->Focus();
    result->Success();
  } else if (method == "setShortcuts") {
    area->SetShortcuts(ShortcutsOf(map));
    result->Success();
  } else if (method == "pointer") {
    area->Pointer(map);
    result->Success();
  } else if (method == "drop") {
    std::vector<std::string> paths;
    const EncodableValue* given = Find(map, "paths");
    const auto* list = given ? std::get_if<EncodableList>(given) : nullptr;
    if (list != nullptr) {
      for (const auto& item : *list) {
        if (const auto* path = std::get_if<std::string>(&item)) {
          paths.push_back(*path);
        }
      }
    }
    area->Drop(DoubleOf(map, "x"), DoubleOf(map, "y"), paths);
    result->Success();
  } else if (method == "snapshot") {
    area->Snapshot(std::move(result));
  } else if (method == "takeNote") {
    area->TakeNote(StringOf(map, "script"), IntOf(map, "wait", 200),
                   std::move(result));
  } else {
    result->NotImplemented();
  }
}

}  // namespace

void OpencordWebAreaPluginCApiRegisterWithRegistrar(
    FlutterDesktopPluginRegistrarRef registrar) {
  auto* windows = flutter::PluginRegistrarManager::GetInstance()
                      ->GetRegistrar<flutter::PluginRegistrarWindows>(registrar);
  windows->AddPlugin(std::make_unique<Plugin>(windows));
}
