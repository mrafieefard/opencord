#include "popout_window.h"

#include <commctrl.h>
#include <dwmapi.h>
#include <windowsx.h>
#include <flutter/standard_method_codec.h>

#include <algorithm>
#include <utility>

#include "resource.h"

// From the engine's flutter_windows_internal.h, which the app's build does
// not ship: both are exported by flutter_windows.dll (see media_window.cpp).
extern "C" {
struct MediaViewProperties {
  int width;
  int height;
};
FLUTTER_EXPORT FlutterDesktopEngineRef FlutterDesktopEngineForId(
    int64_t engine_id);
FLUTTER_EXPORT FlutterDesktopViewControllerRef
FlutterDesktopEngineCreateViewController(
    FlutterDesktopEngineRef engine, const MediaViewProperties* properties);
}

namespace {

constexpr const wchar_t kWindowClass[] = L"OPENCORD_POPOUT";
// The least a window can be made, and what it is at first, in logical
// pixels.
constexpr int kMinWidth = 240;
constexpr int kMinHeight = 160;
constexpr int kDefaultWidth = 640;
constexpr int kDefaultHeight = 400;

const flutter::EncodableValue* Lookup(const flutter::EncodableMap& map,
                                      const char* key) {
  auto entry = map.find(flutter::EncodableValue(key));
  return entry == map.end() ? nullptr : &entry->second;
}

std::optional<int64_t> IntArg(const flutter::EncodableMap& map,
                              const char* key) {
  const flutter::EncodableValue* value = Lookup(map, key);
  if (value == nullptr) return std::nullopt;
  if (const auto* number = std::get_if<int32_t>(value)) return *number;
  if (const auto* number = std::get_if<int64_t>(value)) return *number;
  return std::nullopt;
}

std::string StringArg(const flutter::EncodableMap& map, const char* key) {
  const flutter::EncodableValue* value = Lookup(map, key);
  const auto* text = value ? std::get_if<std::string>(value) : nullptr;
  return text ? *text : std::string();
}

std::wstring Widen(const std::string& text) {
  if (text.empty()) return std::wstring();
  const int length = ::MultiByteToWideChar(
      CP_UTF8, 0, text.c_str(), static_cast<int>(text.size()), nullptr, 0);
  std::wstring wide(length, L'\0');
  ::MultiByteToWideChar(CP_UTF8, 0, text.c_str(), static_cast<int>(text.size()),
                        wide.data(), length);
  return wide;
}

// The frame DWM draws follows the system theme, and without being asked it
// is the light one (see UseDarkFrame in media_window.cpp).
void UseSystemFrame(HWND window) {
  constexpr DWORD kUseImmersiveDarkMode = 20;
  DWORD light = 1;
  DWORD size = sizeof(light);
  if (::RegGetValueW(HKEY_CURRENT_USER,
                     LR"(Software\Microsoft\Windows\CurrentVersion\Themes\Personalize)",
                     L"AppsUseLightTheme", RRF_RT_REG_DWORD, nullptr, &light,
                     &size) != ERROR_SUCCESS) {
    return;
  }
  const BOOL dark = light == 0;
  ::DwmSetWindowAttribute(window, kUseImmersiveDarkMode, &dark, sizeof(dark));
}

constexpr UINT_PTR kViewSubclassId = 1;

// The window's side and bottom borders, which stay (they resize, and DWM
// draws the shadow there); the title bar is the app's.
int FrameX(HWND window) {
  const UINT dpi = ::GetDpiForWindow(window);
  return ::GetSystemMetricsForDpi(SM_CXFRAME, dpi) +
         ::GetSystemMetricsForDpi(SM_CXPADDEDBORDER, dpi);
}

int FrameY(HWND window) {
  const UINT dpi = ::GetDpiForWindow(window);
  return ::GetSystemMetricsForDpi(SM_CYFRAME, dpi) +
         ::GetSystemMetricsForDpi(SM_CXPADDEDBORDER, dpi);
}

const wchar_t* RegisterClassOnce(WNDPROC proc) {
  static bool registered = false;
  if (!registered) {
    WNDCLASSW window_class = {};
    window_class.style = CS_HREDRAW | CS_VREDRAW;
    window_class.lpfnWndProc = proc;
    window_class.hInstance = ::GetModuleHandleW(nullptr);
    window_class.hIcon = ::LoadIconW(window_class.hInstance,
                                     MAKEINTRESOURCEW(IDI_APP_ICON));
    window_class.hCursor = ::LoadCursorW(nullptr, IDC_ARROW);
    window_class.lpszClassName = kWindowClass;
    registered = ::RegisterClassW(&window_class) != 0;
  }
  return kWindowClass;
}

}  // namespace

// One window and its view. [id] is empty while the window is hidden and
// free to be taken.
struct PopoutWindowChannel::Slot {
  PopoutWindowChannel* owner = nullptr;
  std::string id;
  HWND window = nullptr;
  FlutterDesktopViewControllerRef controller = nullptr;
  HWND view = nullptr;
};

PopoutWindowChannel::PopoutWindowChannel(HWND main,
                                         flutter::BinaryMessenger* messenger)
    : main_(main),
      channel_(std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          messenger, "dev.opencord/popout_window",
          &flutter::StandardMethodCodec::GetInstance())) {
  channel_->SetMethodCallHandler([this](const auto& call, auto result) {
    HandleMethodCall(call, std::move(result));
  });
}

PopoutWindowChannel::~PopoutWindowChannel() {
  channel_->SetMethodCallHandler(nullptr);
  // The views are deliberately not destroyed, see Close: the process is on
  // its way out and Windows reclaims the windows with it. A window that gets
  // a message now must not reach a channel that is gone.
  for (auto& slot : slots_) {
    if (slot->window != nullptr) {
      ::SetWindowLongPtrW(slot->window, GWLP_USERDATA, 0);
    }
    slot->owner = nullptr;
  }
}

PopoutWindowChannel::Slot* PopoutWindowChannel::Find(
    const std::string& id) const {
  for (const auto& slot : slots_) {
    if (!slot->id.empty() && slot->id == id) return slot.get();
  }
  return nullptr;
}

std::optional<flutter::EncodableMap> PopoutWindowChannel::Open(
    const flutter::EncodableMap& args) {
  const std::string id = StringArg(args, "id");
  if (id.empty()) return std::nullopt;
  if (Slot* open = Find(id)) {
    Focus(id);
    return OpenedValue(open);
  }
  const std::wstring title = Widen(StringArg(args, "title"));
  const double scale = ::GetDpiForWindow(main_) / 96.0;
  const int width = static_cast<int>(
      std::max<int64_t>(IntArg(args, "width").value_or(kDefaultWidth),
                        kMinWidth) *
      scale);
  const int height = static_cast<int>(
      std::max<int64_t>(IntArg(args, "height").value_or(kDefaultHeight),
                        kMinHeight) *
      scale);

  // A window closed earlier is hidden, not gone: take it and show its view
  // again before making another.
  for (auto& spare : slots_) {
    if (!spare->id.empty()) continue;
    spare->id = id;
    ::SetWindowTextW(spare->window, title.c_str());
    ::SetWindowPos(spare->window, nullptr, 0, 0, width, height,
                   SWP_NOMOVE | SWP_NOZORDER | SWP_NOACTIVATE);
    ::ShowWindow(spare->window, SW_SHOW);
    ::SetForegroundWindow(spare->window);
    return OpenedValue(spare.get());
  }

  const std::optional<int64_t> engine_id = IntArg(args, "engineId");
  FlutterDesktopEngineRef engine =
      engine_id ? FlutterDesktopEngineForId(*engine_id) : nullptr;
  if (engine == nullptr) return std::nullopt;

  auto slot = std::make_unique<Slot>();
  slot->owner = this;
  // Unowned, so it has a taskbar button of its own. The system places it.
  HWND window = ::CreateWindowExW(
      0, RegisterClassOnce(WndProc), title.c_str(),
      WS_OVERLAPPEDWINDOW | WS_CLIPCHILDREN, CW_USEDEFAULT, CW_USEDEFAULT,
      width, height, nullptr, nullptr, ::GetModuleHandleW(nullptr),
      slot.get());
  if (window == nullptr) return std::nullopt;
  slot->window = window;
  UseSystemFrame(window);

  RECT client;
  ::GetClientRect(window, &client);
  const MediaViewProperties properties = {
      static_cast<int>(client.right - client.left),
      static_cast<int>(client.bottom - client.top)};
  slot->controller = FlutterDesktopEngineCreateViewController(engine,
                                                              &properties);
  if (slot->controller == nullptr) {
    ::DestroyWindow(window);
    return std::nullopt;
  }
  slot->view = FlutterDesktopViewGetHWND(
      FlutterDesktopViewControllerGetView(slot->controller));
  ::SetParent(slot->view, window);
  ::MoveWindow(slot->view, 0, 0, client.right - client.left,
               client.bottom - client.top, TRUE);
  // The top resize strip lies over the view: the window answers for it.
  ::SetWindowSubclass(slot->view, ViewProc, kViewSubclassId,
                      reinterpret_cast<DWORD_PTR>(window));
  // The window takes the title bar's room for the app to draw in.
  ::SetWindowPos(window, nullptr, 0, 0, 0, 0,
                 SWP_FRAMECHANGED | SWP_NOMOVE | SWP_NOSIZE | SWP_NOZORDER |
                     SWP_NOACTIVATE);
  slot->id = id;
  Slot* raw = slot.get();
  slots_.push_back(std::move(slot));
  ::ShowWindow(window, SW_SHOW);
  ::SetForegroundWindow(window);
  ::SetFocus(raw->view);
  return OpenedValue(raw);
}

void PopoutWindowChannel::Close(const std::string& id) {
  Slot* slot = Find(id);
  if (slot == nullptr) return;
  // Hidden, never destroyed, and this is not laziness.
  //
  // The window is a view on the app's own engine
  // (FlutterDesktopEngineCreateViewController). The only teardown the
  // embedder exports, FlutterDesktopViewControllerDestroy, "shuts down the
  // engine instance associated with |controller|": the one the main window
  // runs on. Calling it stopped the whole app (see the media viewer's
  // Close). There is no EngineDestroyViewController to call instead.
  //
  // So closing hides the window and frees its place; the next window asked
  // for takes it, view and all, before another is made.
  ::ShowWindow(slot->window, SW_HIDE);
  slot->id.clear();
}

void PopoutWindowChannel::Focus(const std::string& id) {
  Slot* slot = Find(id);
  if (slot == nullptr) return;
  if (::IsIconic(slot->window)) ::ShowWindow(slot->window, SW_RESTORE);
  ::SetForegroundWindow(slot->window);
}

flutter::EncodableMap PopoutWindowChannel::Status(const Slot* slot) const {
  flutter::EncodableMap map;
  map[flutter::EncodableValue("maximized")] =
      flutter::EncodableValue(::IsZoomed(slot->window) != FALSE);
  map[flutter::EncodableValue("fullscreen")] = flutter::EncodableValue(false);
  map[flutter::EncodableValue("tiled")] = flutter::EncodableValue(false);
  map[flutter::EncodableValue("focused")] = flutter::EncodableValue(
      ::GetForegroundWindow() == slot->window ||
      ::GetAncestor(::GetForegroundWindow(), GA_ROOT) == slot->window);
  return map;
}

// The view, the room the app leaves for a shadow (Windows draws its own, so
// none) and the window's state.
flutter::EncodableMap PopoutWindowChannel::OpenedValue(
    const Slot* slot) const {
  flutter::EncodableMap map;
  map[flutter::EncodableValue("view")] = flutter::EncodableValue(
      static_cast<int64_t>(FlutterDesktopViewControllerGetViewId(
          slot->controller)));
  map[flutter::EncodableValue("frameMargin")] = flutter::EncodableValue(0);
  map[flutter::EncodableValue("status")] =
      flutter::EncodableValue(Status(slot));
  return map;
}

void PopoutWindowChannel::SendStatus(Slot* slot) {
  if (slot->id.empty()) return;
  flutter::EncodableMap map = Status(slot);
  map[flutter::EncodableValue("id")] = flutter::EncodableValue(slot->id);
  channel_->InvokeMethod("status",
                         std::make_unique<flutter::EncodableValue>(map));
}

// The system's window menu (restore, move, size, close) at the pointer.
void PopoutWindowChannel::ShowSystemMenu(Slot* slot) {
  HMENU menu = ::GetSystemMenu(slot->window, FALSE);
  if (menu == nullptr) return;
  POINT point;
  ::GetCursorPos(&point);
  const BOOL command = ::TrackPopupMenu(
      menu, TPM_RETURNCMD | TPM_RIGHTBUTTON, point.x, point.y, 0, slot->window,
      nullptr);
  if (command != 0) {
    ::PostMessageW(slot->window, WM_SYSCOMMAND, static_cast<WPARAM>(command),
                   0);
  }
}

LRESULT PopoutWindowChannel::HitTest(HWND window, POINT screen_point) {
  POINT point = screen_point;
  ::ScreenToClient(window, &point);
  if (!::IsZoomed(window) && point.y >= 0 && point.y < FrameY(window)) {
    RECT client;
    ::GetClientRect(window, &client);
    if (point.x < 2 * FrameX(window)) return HTTOPLEFT;
    if (point.x >= client.right - 2 * FrameX(window)) return HTTOPRIGHT;
    return HTTOP;
  }
  return HTCLIENT;
}

LRESULT CALLBACK PopoutWindowChannel::ViewProc(HWND hwnd, UINT message,
                                               WPARAM wparam, LPARAM lparam,
                                               UINT_PTR, DWORD_PTR data) {
  if (message == WM_NCHITTEST) {
    const HWND window = reinterpret_cast<HWND>(data);
    const LRESULT hit =
        HitTest(window, {GET_X_LPARAM(lparam), GET_Y_LPARAM(lparam)});
    // The window answers for the top resize strip.
    if (hit != HTCLIENT) return HTTRANSPARENT;
  }
  return ::DefSubclassProc(hwnd, message, wparam, lparam);
}

void PopoutWindowChannel::SendResized(Slot* slot) {
  if (slot->id.empty() || ::IsIconic(slot->window) ||
      ::IsZoomed(slot->window)) {
    return;
  }
  RECT rect;
  ::GetWindowRect(slot->window, &rect);
  const double scale = ::GetDpiForWindow(slot->window) / 96.0;
  flutter::EncodableMap map;
  map[flutter::EncodableValue("id")] = flutter::EncodableValue(slot->id);
  map[flutter::EncodableValue("width")] = flutter::EncodableValue(
      static_cast<int>((rect.right - rect.left) / scale));
  map[flutter::EncodableValue("height")] = flutter::EncodableValue(
      static_cast<int>((rect.bottom - rect.top) / scale));
  channel_->InvokeMethod("resized",
                         std::make_unique<flutter::EncodableValue>(map));
}

void PopoutWindowChannel::HandleMethodCall(
    const flutter::MethodCall<flutter::EncodableValue>& call,
    std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result) {
  const std::string& method = call.method_name();
  const flutter::EncodableValue* args = call.arguments();
  const auto* map =
      args == nullptr ? nullptr : std::get_if<flutter::EncodableMap>(args);
  if (map == nullptr) {
    result->NotImplemented();
    return;
  }
  if (method == "open") {
    const std::optional<flutter::EncodableMap> opened = Open(*map);
    if (opened) {
      result->Success(flutter::EncodableValue(*opened));
    } else {
      result->Success();
    }
    return;
  }
  Slot* slot = Find(StringArg(*map, "id"));
  if (method == "close") {
    Close(StringArg(*map, "id"));
  } else if (method == "focus") {
    Focus(StringArg(*map, "id"));
  } else if (method == "minimize") {
    if (slot != nullptr) ::ShowWindow(slot->window, SW_MINIMIZE);
  } else if (method == "toggleMaximize") {
    if (slot != nullptr) {
      ::ShowWindow(slot->window,
                   ::IsZoomed(slot->window) ? SW_RESTORE : SW_MAXIMIZE);
    }
  } else if (method == "startDrag") {
    if (slot != nullptr) {
      ::ReleaseCapture();
      ::SendMessageW(slot->window, WM_SYSCOMMAND, SC_MOVE | HTCAPTION, 0);
    }
  } else if (method == "startResize") {
    // Windows resizes from its own borders.
  } else if (method == "showWindowMenu") {
    if (slot != nullptr) ShowSystemMenu(slot);
  } else {
    result->NotImplemented();
    return;
  }
  result->Success();
}

LRESULT CALLBACK PopoutWindowChannel::WndProc(HWND hwnd, UINT message,
                                              WPARAM wparam, LPARAM lparam) {
  if (message == WM_NCCREATE) {
    auto* create = reinterpret_cast<CREATESTRUCTW*>(lparam);
    ::SetWindowLongPtrW(hwnd, GWLP_USERDATA,
                        reinterpret_cast<LONG_PTR>(create->lpCreateParams));
  } else if (auto* slot = reinterpret_cast<Slot*>(
                 ::GetWindowLongPtrW(hwnd, GWLP_USERDATA))) {
    if (slot->owner != nullptr && slot->window == hwnd) {
      return slot->owner->HandleMessage(slot, hwnd, message, wparam, lparam);
    }
  }
  return ::DefWindowProcW(hwnd, message, wparam, lparam);
}

LRESULT PopoutWindowChannel::HandleMessage(Slot* slot, HWND hwnd, UINT message,
                                           WPARAM wparam, LPARAM lparam) {
  // Flutter and its plugins first.
  if (slot->controller != nullptr) {
    LRESULT handled = 0;
    if (FlutterDesktopViewControllerHandleTopLevelWindowProc(
            slot->controller, hwnd, message, wparam, lparam, &handled)) {
      return handled;
    }
  }
  switch (message) {
    case WM_NCCALCSIZE: {
      if (wparam == FALSE) break;
      // The side and bottom borders stay; the client area takes the title
      // bar's place, which the app draws.
      auto* params = reinterpret_cast<NCCALCSIZE_PARAMS*>(lparam);
      RECT& rect = params->rgrc[0];
      rect.left += FrameX(hwnd);
      rect.right -= FrameX(hwnd);
      rect.bottom -= FrameY(hwnd);
      if (::IsZoomed(hwnd)) rect.top += FrameY(hwnd);
      return 0;
    }
    case WM_NCHITTEST: {
      const LRESULT frame = ::DefWindowProcW(hwnd, message, wparam, lparam);
      if (frame != HTCLIENT) return frame;
      return HitTest(hwnd, {GET_X_LPARAM(lparam), GET_Y_LPARAM(lparam)});
    }
    case WM_GETMINMAXINFO: {
      auto* info = reinterpret_cast<MINMAXINFO*>(lparam);
      const double scale = ::GetDpiForWindow(hwnd) / 96.0;
      info->ptMinTrackSize.x =
          static_cast<LONG>(kMinWidth * scale) + 2 * FrameX(hwnd);
      info->ptMinTrackSize.y =
          static_cast<LONG>(kMinHeight * scale) + FrameY(hwnd);
      return 0;
    }
    case WM_SIZE:
      if (slot->view != nullptr) {
        RECT client;
        ::GetClientRect(hwnd, &client);
        ::MoveWindow(slot->view, 0, 0, client.right - client.left,
                     client.bottom - client.top, TRUE);
      }
      SendResized(slot);
      SendStatus(slot);
      return 0;
    case WM_ACTIVATE:
      if (LOWORD(wparam) != WA_INACTIVE && slot->view != nullptr) {
        ::SetFocus(slot->view);
      }
      SendStatus(slot);
      return 0;
    case WM_DPICHANGED: {
      const auto* suggested = reinterpret_cast<const RECT*>(lparam);
      ::SetWindowPos(hwnd, nullptr, suggested->left, suggested->top,
                     suggested->right - suggested->left,
                     suggested->bottom - suggested->top,
                     SWP_NOZORDER | SWP_NOACTIVATE);
      return 0;
    }
    case WM_SETTINGCHANGE:
      // The system theme can change while the window is open.
      UseSystemFrame(hwnd);
      break;
    case WM_ERASEBKGND:
      // The view paints everything.
      return 1;
    case WM_CLOSE:
      // The frame's ×, Alt+F4 and the taskbar's Close ask the app, which
      // closes the window itself.
      if (!slot->id.empty()) {
        flutter::EncodableMap map;
        map[flutter::EncodableValue("id")] = flutter::EncodableValue(slot->id);
        channel_->InvokeMethod("closeRequested",
                               std::make_unique<flutter::EncodableValue>(map));
      }
      return 0;
  }
  return ::DefWindowProcW(hwnd, message, wparam, lparam);
}
