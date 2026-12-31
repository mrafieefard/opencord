#ifndef RUNNER_POPOUT_WINDOW_H_
#define RUNNER_POPOUT_WINDOW_H_

#include <flutter/binary_messenger.h>
#include <flutter/encodable_value.h>
#include <flutter/method_channel.h>
#include <flutter_windows.h>
#include <windows.h>

#include <cstdint>
#include <memory>
#include <optional>
#include <string>
#include <vector>

// The "dev.opencord/popout_window" method channel: a member of a call in a
// window of its own, as many as the app asks for. Each is a top-level window
// with a taskbar button and, as the main window, no title bar of its own:
// the app draws it, and the window keeps the system's side and bottom
// borders to resize from. It holds a second Flutter view on the app's
// engine; the app names each by an id.
//
// A window's view is never destroyed (see Close in the .cpp): closing hides
// the window, and the next window asked for takes a hidden one before a new
// one is made.
class PopoutWindowChannel {
 public:
  PopoutWindowChannel(HWND main, flutter::BinaryMessenger* messenger);
  ~PopoutWindowChannel();

  PopoutWindowChannel(const PopoutWindowChannel&) = delete;
  PopoutWindowChannel& operator=(const PopoutWindowChannel&) = delete;

 private:
  struct Slot;

  static LRESULT CALLBACK WndProc(HWND hwnd, UINT message, WPARAM wparam,
                                  LPARAM lparam);

  LRESULT HandleMessage(Slot* slot, HWND hwnd, UINT message, WPARAM wparam,
                        LPARAM lparam);
  void HandleMethodCall(
      const flutter::MethodCall<flutter::EncodableValue>& call,
      std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result);

  // Shows the window [id]; answers its view's id and state, or nothing if it
  // could not be made.
  std::optional<flutter::EncodableMap> Open(const flutter::EncodableMap& args);
  void Close(const std::string& id);
  void Focus(const std::string& id);
  Slot* Find(const std::string& id) const;
  void SendResized(Slot* slot);
  void SendStatus(Slot* slot);
  flutter::EncodableMap OpenedValue(const Slot* slot) const;
  flutter::EncodableMap Status(const Slot* slot) const;
  void ShowSystemMenu(Slot* slot);

  // What the pointer is over, in the window's own frame: the top resize
  // strip is answered by the top-level window, the rest is the view's.
  static LRESULT HitTest(HWND window, POINT screen_point);
  static LRESULT CALLBACK ViewProc(HWND hwnd, UINT message, WPARAM wparam,
                                   LPARAM lparam, UINT_PTR subclass,
                                   DWORD_PTR data);

  HWND main_;
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>> channel_;
  std::vector<std::unique_ptr<Slot>> slots_;
};

#endif  // RUNNER_POPOUT_WINDOW_H_
