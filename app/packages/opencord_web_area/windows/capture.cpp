// See capture.h.
//
// The pipeline follows the webview_windows package (graphics_context.cc,
// texture_bridge.cc, texture_bridge_gpu.cc), written again here over ABI
// headers and WRL instead of C++/WinRT. Its notice:
//
//   BSD 3-Clause License
//
//   Copyright (c) 2021 Niklas Schulze
//   All rights reserved.
//
//   Redistribution and use in source and binary forms, with or without
//   modification, are permitted provided that the following conditions are
//   met:
//
//   1. Redistributions of source code must retain the above copyright
//      notice, this list of conditions and the following disclaimer.
//
//   2. Redistributions in binary form must reproduce the above copyright
//      notice, this list of conditions and the following disclaimer in the
//      documentation and/or other materials provided with the distribution.
//
//   3. Neither the name of the copyright holder nor the names of its
//      contributors may be used to endorse or promote products derived from
//      this software without specific prior written permission.
//
//   THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS "AS
//   IS" AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED
//   TO, THE IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A
//   PARTICULAR PURPOSE ARE DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT
//   HOLDER OR CONTRIBUTORS BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL,
//   SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT LIMITED
//   TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES; LOSS OF USE, DATA, OR
//   PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON ANY THEORY OF
//   LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT (INCLUDING
//   NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE OF THIS
//   SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.

#include "capture.h"

#include <DispatcherQueue.h>
#include <d3d11.h>
#include <dxgi.h>
#include <roapi.h>
#include <windows.foundation.h>
#include <windows.graphics.capture.h>
#include <windows.graphics.directx.direct3d11.h>
#include <windows.graphics.directx.direct3d11.interop.h>
#include <windows.system.h>
#include <windows.ui.composition.h>
#include <wrl.h>
#include <wrl/wrappers/corewrappers.h>

#include <algorithm>
#include <cstdio>
#include <cstring>
#include <mutex>

namespace opencord_web_area {

namespace {

using Microsoft::WRL::Callback;
using Microsoft::WRL::ComPtr;
using Microsoft::WRL::Wrappers::HStringReference;
namespace wgc = ABI::Windows::Graphics::Capture;
namespace wuc = ABI::Windows::UI::Composition;
namespace d3d = ABI::Windows::Graphics::DirectX::Direct3D11;
namespace wf = ABI::Windows::Foundation;

constexpr auto kFormat =
    ABI::Windows::Graphics::DirectX::DirectXPixelFormat_B8G8R8A8UIntNormalized;
// Two, so the page can draw the next frame while this one is copied.
constexpr INT32 kBuffers = 2;

std::string Failed(const char* what, HRESULT status) {
  char text[128];
  snprintf(text, sizeof(text), "%s failed (0x%08lx)", what,
           static_cast<unsigned long>(status));
  return text;
}

template <typename T, size_t N>
HRESULT Factory(const wchar_t (&name)[N], T** out) {
  return RoGetActivationFactory(HStringReference(name).Get(),
                                IID_PPV_ARGS(out));
}

// The texture Flutter reads: shared by handle with Flutter's own device.
struct Shared {
  ComPtr<ID3D11Texture2D> texture;
  HANDLE handle = nullptr;
  UINT width = 0;
  UINT height = 0;
};

}  // namespace

struct Gpu::Parts {
  flutter::TextureRegistrar* textures = nullptr;
  ComPtr<ABI::Windows::System::IDispatcherQueueController> queue;
  ComPtr<ID3D11Device> device;
  ComPtr<ID3D11DeviceContext> context;
  ComPtr<d3d::IDirect3DDevice> winrt_device;
  ComPtr<wuc::ICompositor> compositor;
  ComPtr<wgc::IGraphicsCaptureItemStatics> items;
  ComPtr<wgc::IDirect3D11CaptureFramePoolStatics> pools;
};

Gpu::Gpu(std::unique_ptr<Parts> parts) : parts_(std::move(parts)) {}
Gpu::~Gpu() = default;

std::unique_ptr<Gpu> Gpu::Start(flutter::TextureRegistrar* textures,
                                IDXGIAdapter* adapter, std::string* why) {
  if (textures == nullptr) {
    *why = "no texture registrar";
    return nullptr;
  }
  // Flutter opens the texture on its own adapter, so the copy is made on the
  // same one; a shared texture from another adapter won't open. On a PC
  // without a GPU driver that adapter is the software one (Microsoft Basic
  // Render Driver), and this works there too. There is none only when
  // Flutter itself draws in software, after its EGL setup failed.
  if (adapter == nullptr) {
    *why = "Flutter draws in software, with no Direct3D adapter";
    return nullptr;
  }
  auto parts = std::make_unique<Parts>();
  parts->textures = textures;

  ComPtr<wgc::IGraphicsCaptureSessionStatics> sessions;
  HRESULT status =
      Factory(RuntimeClass_Windows_Graphics_Capture_GraphicsCaptureSession,
              sessions.GetAddressOf());
  if (FAILED(status)) {
    *why = Failed("Graphics Capture", status);
    return nullptr;
  }
  boolean supported = false;
  if (FAILED(sessions->IsSupported(&supported)) || !supported) {
    *why = "Graphics Capture isn't supported on this Windows";
    return nullptr;
  }

  // The compositor and the frame pool's events need a dispatcher queue on
  // this thread; the runner may have made one already.
  ComPtr<ABI::Windows::System::IDispatcherQueueStatics> queues;
  ComPtr<ABI::Windows::System::IDispatcherQueue> current;
  if (SUCCEEDED(Factory(RuntimeClass_Windows_System_DispatcherQueue,
                        queues.GetAddressOf()))) {
    queues->GetForCurrentThread(&current);
  }
  if (!current) {
    DispatcherQueueOptions options{sizeof(DispatcherQueueOptions),
                                   DQTYPE_THREAD_CURRENT, DQTAT_COM_STA};
    status = CreateDispatcherQueueController(
        options, reinterpret_cast<PDISPATCHERQUEUECONTROLLER*>(
                     parts->queue.GetAddressOf()));
    if (FAILED(status)) {
      *why = Failed("the dispatcher queue", status);
      return nullptr;
    }
  }

  status = D3D11CreateDevice(adapter, D3D_DRIVER_TYPE_UNKNOWN, nullptr,
                             D3D11_CREATE_DEVICE_BGRA_SUPPORT, nullptr, 0,
                             D3D11_SDK_VERSION, &parts->device, nullptr,
                             &parts->context);
  if (FAILED(status)) {
    *why = Failed("Direct3D", status);
    return nullptr;
  }
  ComPtr<IDXGIDevice> dxgi;
  ComPtr<IInspectable> inspectable;
  status = parts->device.As(&dxgi);
  if (SUCCEEDED(status)) {
    status = CreateDirect3D11DeviceFromDXGIDevice(dxgi.Get(), &inspectable);
  }
  if (SUCCEEDED(status)) status = inspectable.As(&parts->winrt_device);
  if (FAILED(status)) {
    *why = Failed("the capture device", status);
    return nullptr;
  }

  ComPtr<IInspectable> made;
  status = RoActivateInstance(
      HStringReference(RuntimeClass_Windows_UI_Composition_Compositor).Get(),
      &made);
  if (SUCCEEDED(status)) status = made.As(&parts->compositor);
  if (FAILED(status)) {
    *why = Failed("the compositor", status);
    return nullptr;
  }
  status = Factory(RuntimeClass_Windows_Graphics_Capture_GraphicsCaptureItem,
                   parts->items.GetAddressOf());
  if (SUCCEEDED(status)) {
    status = Factory(
        RuntimeClass_Windows_Graphics_Capture_Direct3D11CaptureFramePool,
        parts->pools.GetAddressOf());
  }
  if (FAILED(status)) {
    *why = Failed("the capture factories", status);
    return nullptr;
  }
  return std::unique_ptr<Gpu>(new Gpu(std::move(parts)));
}

struct Capture::State {
  Gpu::Parts* gpu = nullptr;
  ComPtr<wuc::IVisual> root;
  ComPtr<wuc::IVisual> page;
  ComPtr<wgc::IGraphicsCaptureItem> item;
  ComPtr<wgc::IDirect3D11CaptureFramePool> pool;
  ComPtr<wgc::IGraphicsCaptureSession> session;
  EventRegistrationToken arrived{};
  int width = 1;
  int height = 1;
  int64_t texture_id = -1;
  std::unique_ptr<flutter::TextureVariant> variant;

  // The latest frame. Written here, read by Flutter's raster thread.
  std::mutex lock;
  Shared shared;
  // Only the raster thread touches this: Flutter reads it after asking.
  FlutterDesktopGpuSurfaceDescriptor given{};

  const FlutterDesktopGpuSurfaceDescriptor* Describe() {
    std::lock_guard<std::mutex> hold(lock);
    if (!shared.texture) return nullptr;
    // Flutter gives it back through `release_callback`.
    shared.texture->AddRef();
    given = {};
    given.struct_size = sizeof(FlutterDesktopGpuSurfaceDescriptor);
    given.handle = shared.handle;
    given.width = given.visible_width = shared.width;
    given.height = given.visible_height = shared.height;
    given.format = kFlutterDesktopPixelFormatNone;
    given.release_context = shared.texture.Get();
    given.release_callback = [](void* texture) {
      static_cast<ID3D11Texture2D*>(texture)->Release();
    };
    return &given;
  }

  void FrameArrived() {
    if (!pool) return;
    ComPtr<wgc::IDirect3D11CaptureFrame> frame;
    if (FAILED(pool->TryGetNextFrame(&frame)) || !frame) return;
    ComPtr<d3d::IDirect3DSurface> surface;
    ABI::Windows::Graphics::SizeInt32 content{};
    if (FAILED(frame->get_Surface(&surface)) ||
        FAILED(frame->get_ContentSize(&content))) {
      return;
    }
    ComPtr<
        ::Windows::Graphics::DirectX::Direct3D11::IDirect3DDxgiInterfaceAccess>
        access;
    ComPtr<ID3D11Texture2D> source;
    if (FAILED(surface.As(&access)) ||
        FAILED(access->GetInterface(IID_PPV_ARGS(&source)))) {
      return;
    }
    D3D11_TEXTURE2D_DESC given_desc{};
    source->GetDesc(&given_desc);
    // A frame drawn before a resize is the old size until the pool catches
    // up: only its drawn part is copied.
    UINT copy_width =
        (std::min<UINT>)(given_desc.Width,
                         static_cast<UINT>((std::max)(1, content.Width)));
    UINT copy_height =
        (std::min<UINT>)(given_desc.Height,
                         static_cast<UINT>((std::max)(1, content.Height)));
    Shared target;
    {
      std::lock_guard<std::mutex> hold(lock);
      target = shared;
    }
    if (!target.texture || target.width != copy_width ||
        target.height != copy_height) {
      target = Make(copy_width, copy_height);
      if (!target.texture) return;
    }
    D3D11_BOX box{0, 0, 0, copy_width, copy_height, 1};
    gpu->context->CopySubresourceRegion(target.texture.Get(), 0, 0, 0, 0,
                                        source.Get(), 0, &box);
    gpu->context->Flush();
    {
      std::lock_guard<std::mutex> hold(lock);
      shared = target;
    }
    gpu->textures->MarkTextureFrameAvailable(texture_id);
  }

  Shared Make(UINT wide, UINT high) {
    Shared made;
    D3D11_TEXTURE2D_DESC desc{};
    desc.Width = wide;
    desc.Height = high;
    desc.MipLevels = 1;
    desc.ArraySize = 1;
    desc.Format = DXGI_FORMAT_B8G8R8A8_UNORM;
    desc.SampleDesc.Count = 1;
    desc.Usage = D3D11_USAGE_DEFAULT;
    desc.BindFlags = D3D11_BIND_RENDER_TARGET | D3D11_BIND_SHADER_RESOURCE;
    desc.MiscFlags = D3D11_RESOURCE_MISC_SHARED;
    ComPtr<IDXGIResource> resource;
    if (FAILED(gpu->device->CreateTexture2D(&desc, nullptr, &made.texture)) ||
        FAILED(made.texture.As(&resource)) ||
        FAILED(resource->GetSharedHandle(&made.handle))) {
      return Shared{};
    }
    made.width = wide;
    made.height = high;
    return made;
  }

  void Stop() {
    if (pool) pool->remove_FrameArrived(arrived);
    ComPtr<wf::IClosable> closable;
    if (session && SUCCEEDED(session.As(&closable))) closable->Close();
    if (pool && SUCCEEDED(pool.As(&closable))) closable->Close();
    session.Reset();
    pool.Reset();
    item.Reset();
    page.Reset();
    root.Reset();
  }
};

Capture::Capture(std::shared_ptr<State> state) : state_(std::move(state)) {}

std::unique_ptr<Capture> Capture::Start(Gpu* gpu, std::string* why) {
  auto state = std::make_shared<State>();
  Gpu::Parts* parts = gpu->parts();
  state->gpu = parts;

  // The page draws into `page`, which always fills `root`; `root` has the
  // page's size and is what's captured.
  ComPtr<wuc::IContainerVisual> root;
  ComPtr<wuc::IContainerVisual> page;
  ComPtr<wuc::IVisual2> page2;
  ComPtr<wuc::IVisualCollection> children;
  HRESULT status = parts->compositor->CreateContainerVisual(&root);
  if (SUCCEEDED(status)) status = root.As(&state->root);
  if (SUCCEEDED(status)) {
    status = state->root->put_Size(wf::Numerics::Vector2{1, 1});
  }
  if (SUCCEEDED(status))
    status = parts->compositor->CreateContainerVisual(&page);
  if (SUCCEEDED(status)) status = page.As(&state->page);
  if (SUCCEEDED(status)) status = page.As(&page2);
  if (SUCCEEDED(status)) {
    status = page2->put_RelativeSizeAdjustment(wf::Numerics::Vector2{1, 1});
  }
  if (SUCCEEDED(status)) status = root->get_Children(&children);
  if (SUCCEEDED(status)) status = children->InsertAtTop(state->page.Get());
  if (FAILED(status)) {
    *why = Failed("the page's visual", status);
    return nullptr;
  }

  status = parts->items->CreateFromVisual(state->root.Get(), &state->item);
  if (SUCCEEDED(status)) {
    status = parts->pools->Create(parts->winrt_device.Get(), kFormat, kBuffers,
                                  ABI::Windows::Graphics::SizeInt32{1, 1},
                                  &state->pool);
  }
  if (SUCCEEDED(status)) {
    std::weak_ptr<State> weak = state;
    status = state->pool->add_FrameArrived(
        Callback<wf::ITypedEventHandler<wgc::Direct3D11CaptureFramePool*,
                                        IInspectable*>>(
            [weak](wgc::IDirect3D11CaptureFramePool*,
                   IInspectable*) -> HRESULT {
              if (auto alive = weak.lock()) alive->FrameArrived();
              return S_OK;
            })
            .Get(),
        &state->arrived);
  }
  if (SUCCEEDED(status)) {
    status =
        state->pool->CreateCaptureSession(state->item.Get(), &state->session);
  }
  if (FAILED(status)) {
    state->Stop();
    *why = Failed("the capture", status);
    return nullptr;
  }

  State* raw = state.get();
  state->variant =
      std::make_unique<flutter::TextureVariant>(flutter::GpuSurfaceTexture(
          kFlutterDesktopGpuSurfaceTypeDxgiSharedHandle,
          [raw](size_t, size_t) { return raw->Describe(); }));
  state->texture_id = parts->textures->RegisterTexture(state->variant.get());
  if (state->texture_id < 0) {
    state->Stop();
    *why = "Flutter refused the texture";
    return nullptr;
  }
  status = state->session->StartCapture();
  if (FAILED(status)) {
    state->Stop();
    parts->textures->UnregisterTexture(state->texture_id, [state]() {});
    *why = Failed("starting the capture", status);
    return nullptr;
  }
  return std::unique_ptr<Capture>(new Capture(std::move(state)));
}

Capture::~Capture() {
  state_->Stop();
  // Flutter may still be reading the texture: the state, and the variant it
  // asks, stay until it says it's done.
  std::shared_ptr<State> keep = state_;
  state_->gpu->textures->UnregisterTexture(state_->texture_id, [keep]() {});
}

IUnknown* Capture::target() const { return state_->page.Get(); }

int64_t Capture::texture_id() const { return state_->texture_id; }

void Capture::Resize(int width, int height) {
  width = (std::max)(1, width);
  height = (std::max)(1, height);
  if (width == state_->width && height == state_->height) return;
  state_->width = width;
  state_->height = height;
  if (state_->root) {
    state_->root->put_Size(wf::Numerics::Vector2{static_cast<float>(width),
                                                 static_cast<float>(height)});
  }
  if (state_->pool) {
    state_->pool->Recreate(state_->gpu->winrt_device.Get(), kFormat, kBuffers,
                           ABI::Windows::Graphics::SizeInt32{width, height});
  }
}

bool Capture::ReadPixels(std::vector<uint8_t>* bytes, int* width, int* height,
                         int* stride) {
  Shared shared;
  {
    std::lock_guard<std::mutex> hold(state_->lock);
    shared = state_->shared;
  }
  if (!shared.texture) return false;
  D3D11_TEXTURE2D_DESC desc{};
  shared.texture->GetDesc(&desc);
  desc.Usage = D3D11_USAGE_STAGING;
  desc.BindFlags = 0;
  desc.CPUAccessFlags = D3D11_CPU_ACCESS_READ;
  desc.MiscFlags = 0;
  ComPtr<ID3D11Texture2D> staging;
  ID3D11DeviceContext* context = state_->gpu->context.Get();
  if (FAILED(state_->gpu->device->CreateTexture2D(&desc, nullptr, &staging))) {
    return false;
  }
  context->CopyResource(staging.Get(), shared.texture.Get());
  D3D11_MAPPED_SUBRESOURCE mapped{};
  if (FAILED(context->Map(staging.Get(), 0, D3D11_MAP_READ, 0, &mapped))) {
    return false;
  }
  size_t row = static_cast<size_t>(shared.width) * 4;
  bytes->resize(row * shared.height);
  const auto* from = static_cast<const uint8_t*>(mapped.pData);
  for (UINT y = 0; y < shared.height; y++) {
    std::memcpy(bytes->data() + row * y, from + mapped.RowPitch * y, row);
  }
  context->Unmap(staging.Get(), 0);
  *width = static_cast<int>(shared.width);
  *height = static_cast<int>(shared.height);
  *stride = static_cast<int>(row);
  return true;
}

}  // namespace opencord_web_area
