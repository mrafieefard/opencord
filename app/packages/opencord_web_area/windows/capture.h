// A WebView2 composition visual shown inside Flutter (plugin pages plan
// Task 11, spec §6): Windows Graphics Capture copies the visual into a
// Direct3D texture that Flutter draws as a GPU surface texture.
//
// Everything here runs on the platform thread, except the descriptor Flutter
// asks for on its raster thread, which only reads the latest texture under a
// lock.

#ifndef OPENCORD_WEB_AREA_CAPTURE_H_
#define OPENCORD_WEB_AREA_CAPTURE_H_

// clang-format off
#include <windows.h>
// clang-format on
#include <dxgi.h>
#include <flutter/texture_registrar.h>
#include <unknwn.h>

#include <cstdint>
#include <memory>
#include <string>
#include <vector>

namespace opencord_web_area {

// The pieces every capture shares: a Direct3D device, a compositor and the
// capture factories. One per plugin.
class Gpu {
 public:
  // Null when this machine can't capture, with the reason in `why`.
  // `adapter` is the one Flutter draws with.
  static std::unique_ptr<Gpu> Start(flutter::TextureRegistrar* textures,
                                    IDXGIAdapter* adapter, std::string* why);
  ~Gpu();

  struct Parts;
  Parts* parts() const { return parts_.get(); }

 private:
  explicit Gpu(std::unique_ptr<Parts> parts);
  std::unique_ptr<Parts> parts_;
};

// One area's visual, its capture and its Flutter texture.
class Capture {
 public:
  // Null when the capture can't start, with the reason in `why`.
  static std::unique_ptr<Capture> Start(Gpu* gpu, std::string* why);
  // Stops the capture and gives the texture back to Flutter.
  ~Capture();

  // What the composition controller draws into (`put_RootVisualTarget`).
  IUnknown* target() const;
  int64_t texture_id() const;
  // The page's size in physical pixels.
  void Resize(int width, int height);
  // The last frame as BGRA rows, `stride` bytes apart; false when there's
  // none yet.
  bool ReadPixels(std::vector<uint8_t>* bytes, int* width, int* height,
                  int* stride);

  struct State;

 private:
  explicit Capture(std::shared_ptr<State> state);
  std::shared_ptr<State> state_;
};

}  // namespace opencord_web_area

#endif  // OPENCORD_WEB_AREA_CAPTURE_H_
