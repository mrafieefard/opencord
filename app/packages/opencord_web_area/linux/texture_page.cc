// Plugin pages drawn inside Flutter (texture_page.h): the compositor, the
// remote engine, and one FlTextureGL per view (a page's toplevel, and each
// of its popups).
//
// Frames. The compositor gives one frame per view at a time and nothing
// newer until it is presented (view_presented). A shown page's frame waits
// in its texture until Flutter's raster thread uploads it (populate), and
// is presented from the main loop after; a hidden page's frames are
// presented at once and dropped, so its texture keeps the last frame shown.
// A frame is dropped as soon as it is uploaded: a GPU frame holds the
// buffer's file descriptors.
//
// GPU frames are imported into Flutter's own context (EGLImage) when GDK
// draws with EGL on the render node the compositor offers; otherwise the
// compositor reads them back to pixels. An import that fails at run time
// drops that frame and switches the compositor to read-back for good.
//
// Lifetimes. Textures are unregistered when their view or page goes and
// unreferenced a second later: Flutter looks a texture up without holding
// it while it draws. What the raster thread shares with the main thread
// (`Shared`) is reference counted, and every main-loop step looks its page
// up again by area.

#include "texture_page.h"

#include <epoxy/gl.h>
#include <gtk/gtk.h>
#include <sys/resource.h>
#include <sys/wait.h>
#include <unistd.h>

#include <algorithm>
#include <cmath>
#include <map>
#include <memory>
#include <mutex>
#include <optional>
#include <signal.h>
#include <vector>

#include "oc_compositor.h"
#include "oc_gpu.h"
#include "oc_remote_engine.h"
#include "texture_page_import.h"
#include "texture_page_input.h"

namespace {

// Flutter looks textures up without a reference while it draws: one
// unregistered is kept this long before it is let go.
constexpr guint kTextureGraceMs = 1000;
// How long quit() waits for the helpers, as the engine's own SIGKILL timer.
constexpr int kQuitWaitMs = 2000;
// The widest or tallest page (the compositor's own cap is the same).
constexpr int kMaxSide = 16384;
// What a frame's upload left for the main loop: present the view, and
// whether an import failed (and why).
struct Uploaded {
  int64_t area = 0;
  uint32_t view = 0;
  bool import_failed = false;
  std::string why;
};

class Pages;

// Shared by the textures (raster thread) and the pages (main thread).
struct Shared {
  std::mutex lock;
  std::vector<GLuint> graveyard;  // GL textures to delete, under `lock`
  std::vector<Uploaded> uploaded;  // under `lock`
  bool idle_queued = false;        // under `lock`
  Pages* pages = nullptr;          // main thread only; null once freed
};

}  // namespace

// --- The texture ---------------------------------------------------------------

G_DECLARE_FINAL_TYPE(OcPageTexture, oc_page_texture, OC, PAGE_TEXTURE,
                     FlTextureGL)

struct _OcPageTexture {
  FlTextureGL parent_instance;
  std::shared_ptr<Shared>* shared;
  std::mutex* lock;
  // Under `lock`: the frame waiting for populate, and whose it is.
  std::shared_ptr<oc::Frame>* pending;
  int64_t area;
  uint32_t view;
  // Raster thread only.
  GLuint name;
  int width, height;
  bool own_storage;  // false once a GPU frame's import touched it
};

G_DEFINE_TYPE(OcPageTexture, oc_page_texture, fl_texture_gl_get_type())

namespace {

void QueuePresents(const std::shared_ptr<Shared>& shared);

}  // namespace

static gboolean oc_page_texture_populate(FlTextureGL* texture,
                                         uint32_t* target,
                                         uint32_t* name,
                                         uint32_t* width,
                                         uint32_t* height,
                                         GError** error) {
  auto* self = OC_PAGE_TEXTURE(texture);
  std::shared_ptr<Shared> shared = *self->shared;
  std::vector<GLuint> dead;
  {
    std::lock_guard<std::mutex> hold(shared->lock);
    dead.swap(shared->graveyard);
  }
  if (!dead.empty())
    glDeleteTextures(static_cast<GLsizei>(dead.size()), dead.data());
  if (self->name == 0) {
    glGenTextures(1, &self->name);
    glBindTexture(GL_TEXTURE_2D, self->name);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_LINEAR);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, GL_LINEAR);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_S, GL_CLAMP_TO_EDGE);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_T, GL_CLAMP_TO_EDGE);
    const uint32_t clear = 0;
    glTexImage2D(GL_TEXTURE_2D, 0, GL_RGBA, 1, 1, 0, GL_RGBA,
                 GL_UNSIGNED_BYTE, &clear);
    self->width = self->height = 1;
    self->own_storage = true;
  }
  std::shared_ptr<oc::Frame> frame;
  {
    std::lock_guard<std::mutex> hold(*self->lock);
    frame.swap(*self->pending);
  }
  if (frame) {
    Uploaded done{frame->area, frame->view, false, ""};
    if (frame->has_pixels &&
        frame->pixels.size() >= static_cast<size_t>(frame->width) *
                                    frame->height * 4) {
      glBindTexture(GL_TEXTURE_2D, self->name);
      glPixelStorei(GL_UNPACK_ALIGNMENT, 4);
      if (self->own_storage && frame->width == self->width &&
          frame->height == self->height) {
        glTexSubImage2D(GL_TEXTURE_2D, 0, 0, 0, frame->width, frame->height,
                        GL_RGBA, GL_UNSIGNED_BYTE, frame->pixels.data());
      } else {
        glTexImage2D(GL_TEXTURE_2D, 0, GL_RGBA, frame->width, frame->height,
                     0, GL_RGBA, GL_UNSIGNED_BYTE, frame->pixels.data());
        self->own_storage = true;
      }
      self->width = frame->width;
      self->height = frame->height;
    } else if (frame->dmabuf) {
      // The next frame of pixels needs new storage: writing into this one's
      // would write into the page's own buffer, or into none if refused.
      self->own_storage = false;
      if (oc::ImportDmabuf(*frame->dmabuf, self->name, &done.why)) {
        self->width = frame->width;
        self->height = frame->height;
      } else {
        done.import_failed = true;
      }
    }
    // The buffer's file descriptors go now; the texture keeps the picture.
    frame.reset();
    {
      std::lock_guard<std::mutex> hold(shared->lock);
      shared->uploaded.push_back(std::move(done));
    }
    QueuePresents(shared);
  }
  *target = GL_TEXTURE_2D;
  *name = self->name;
  *width = static_cast<uint32_t>(self->width);
  *height = static_cast<uint32_t>(self->height);
  return TRUE;
}

static void oc_page_texture_finalize(GObject* object) {
  auto* self = OC_PAGE_TEXTURE(object);
  if (self->name != 0) {
    // No GL context here: the next populate of any page deletes it.
    std::lock_guard<std::mutex> hold((*self->shared)->lock);
    (*self->shared)->graveyard.push_back(self->name);
  }
  delete self->pending;
  delete self->lock;
  delete self->shared;
  G_OBJECT_CLASS(oc_page_texture_parent_class)->finalize(object);
}

static void oc_page_texture_class_init(OcPageTextureClass* klass) {
  FL_TEXTURE_GL_CLASS(klass)->populate = oc_page_texture_populate;
  G_OBJECT_CLASS(klass)->finalize = oc_page_texture_finalize;
}

static void oc_page_texture_init(OcPageTexture* self) {
  self->shared = new std::shared_ptr<Shared>();
  self->lock = new std::mutex();
  self->pending = new std::shared_ptr<oc::Frame>();
}

namespace {

OcPageTexture* NewTexture(const std::shared_ptr<Shared>& shared,
                          int64_t area,
                          uint32_t view) {
  auto* texture =
      OC_PAGE_TEXTURE(g_object_new(oc_page_texture_get_type(), nullptr));
  *texture->shared = shared;
  texture->area = area;
  texture->view = view;
  return texture;
}

// Takes the waiting frame out of `texture` (its view is gone, or hidden).
std::shared_ptr<oc::Frame> TakePending(OcPageTexture* texture) {
  std::shared_ptr<oc::Frame> frame;
  std::lock_guard<std::mutex> hold(*texture->lock);
  frame.swap(*texture->pending);
  return frame;
}

// --- The pages -------------------------------------------------------------------

struct Popup {
  OcPageTexture* texture = nullptr;
  oc::ViewRect buffer;
};

struct Page {
  OcPageTexture* main = nullptr;
  uint32_t main_view = 0;  // the toplevel's view; 0 while unmapped
  std::map<uint32_t, Popup> popups;
  std::vector<uint32_t> popup_order;  // bottom first
  bool visible = false;
  bool placed = false;
  int width = 0, height = 0, scale = 0;
  int64_t buttons = 0;  // Flutter's bits held down
  bool drew = false;    // its toplevel's first frame has come
  bool interactive = true;  // takes input (not covered, not passive)
  bool wants_keys = false;  // has Flutter's focus (focus, until blur)
  // The last frame of the toplevel shown, while it has pixels.
  std::shared_ptr<oc::Frame> last;
};

class Pages : public oc::TexturePages {
 public:
  Pages(FlView* view,
        FlTextureRegistrar* registrar,
        const oc::TexturePagesHost& host)
      : view_(view), registrar_(registrar), host_(host),
        shared_(std::make_shared<Shared>()) {
    g_object_ref(view_);
    g_object_ref(registrar_);
    shared_->pages = this;
  }

  ~Pages() override {
    g_signal_handlers_disconnect_by_data(view_, this);
    input_.reset();
    if (engine_ != nullptr) remote_engine_free(engine_);
    engine_ = nullptr;
    std::vector<int64_t> areas;
    for (auto& [area, page] : pages_) areas.push_back(area);
    for (int64_t area : areas) remove_page(area);
    compositor_.reset();
    shared_->pages = nullptr;
    g_object_unref(registrar_);
    g_object_unref(view_);
  }

  // Makes the compositor and the engine; false with `*why`.
  bool Start(const char* helper, const char* library, std::string* why);

  const OcWebApi* api() override { return remote_engine_api(engine_); }

  int64_t add_page(int64_t area) override {
    Page& page = pages_[area];
    if (page.main == nullptr) {
      page.main = NewTexture(shared_, area, 0);
      fl_texture_registrar_register_texture(registrar_, FL_TEXTURE(page.main));
    }
    return fl_texture_get_id(FL_TEXTURE(page.main));
  }

  void place(int64_t area, double width, double height, bool visible,
             bool interactive) override;
  void focus(int64_t area) override;
  void pointer(int64_t area, const std::string& phase, double x, double y,
               int64_t buttons, double dx, double dy) override;
  void blur(int64_t area) override;
  bool snapshot(int64_t area, std::vector<uint8_t>* bgra, int* width,
                int* height) override;
  void remove_page(int64_t area) override;

  bool dir_busy(const std::string& dir) override {
    return remote_engine_dir_busy(engine_, dir);
  }

  std::string frames_line() override { return frames_line_; }
  void quit() override;

  // The raster thread uploaded frames: present them.
  void Presented(std::vector<Uploaded> done);

 private:
  static Pages* Of(void* data) { return static_cast<Pages*>(data); }
  static void OnViewAdded(void* data, int64_t area, uint32_t view, bool popup);
  static void OnViewMoved(void* data, int64_t area, uint32_t view,
                          oc::ViewRect buffer, oc::ViewRect geometry);
  static void OnViewRemoved(void* data, int64_t area, uint32_t view);
  static void OnFrame(void* data, std::shared_ptr<oc::Frame> frame);
  static void OnClientGone(void* data, int client_id);

  // The scale the window is drawn at now.
  int Scale() const {
    return std::max(1, gtk_widget_get_scale_factor(GTK_WIDGET(view_)));
  }
  // The window's scale changed. Dart has nothing to tell: each page's place
  // in logical pixels is what it was. Hidden pages too, for when they show.
  static void OnScaleChanged(GObject*, GParamSpec*, gpointer data) {
    auto* self = static_cast<Pages*>(data);
    const int scale = self->Scale();
    for (auto& [area, page] : self->pages_) {
      if (!page.placed || page.scale == scale) continue;
      page.scale = scale;
      self->compositor_->set_size(area, page.width, page.height, scale);
    }
  }
  Page* Find(int64_t area) {
    auto found = pages_.find(area);
    return found == pages_.end() ? nullptr : &found->second;
  }
  void Unregister(OcPageTexture* texture);
  void TellPopups(int64_t area, const Page& page);
  // A frame given back without drawing it, from the main loop.
  void PresentLater(int64_t area, uint32_t view);
  void Buttons(int64_t area, Page& page, int64_t now);
  // Gives the keyboard to the page that may have it now, if any.
  void UpdateKeyboard();
  void Log(const std::string& line) {
    if (host_.log)
      host_.log(host_.data, line.c_str());
    else
      g_message("opencord web area: %s", line.c_str());
  }

  FlView* view_;
  FlTextureRegistrar* registrar_;
  oc::TexturePagesHost host_;
  std::shared_ptr<Shared> shared_;
  std::unique_ptr<oc::Compositor> compositor_;
  std::unique_ptr<oc::HostInput> input_;
  RemoteEngine* engine_ = nullptr;
  std::map<int64_t, Page> pages_;
  std::string frames_line_;
  std::string kinds_seen_;
  bool imports_ = false;  // the embedder imports GPU frames (until one fails)
};

void QueuePresents(const std::shared_ptr<Shared>& shared) {
  {
    std::lock_guard<std::mutex> hold(shared->lock);
    if (shared->idle_queued) return;
    shared->idle_queued = true;
  }
  // The idle holds the shared part; the pages may be gone by then.
  g_idle_add_full(
      G_PRIORITY_DEFAULT,
      [](gpointer data) -> gboolean {
        auto* shared = static_cast<std::shared_ptr<Shared>*>(data);
        std::vector<Uploaded> done;
        {
          std::lock_guard<std::mutex> hold((*shared)->lock);
          done.swap((*shared)->uploaded);
          (*shared)->idle_queued = false;
        }
        if ((*shared)->pages != nullptr)
          (*shared)->pages->Presented(std::move(done));
        return G_SOURCE_REMOVE;
      },
      new std::shared_ptr<Shared>(shared),
      [](gpointer data) {
        delete static_cast<std::shared_ptr<Shared>*>(data);
      });
}

void Pages::Presented(std::vector<Uploaded> done) {
  for (const Uploaded& u : done) {
    if (u.import_failed && imports_) {
      imports_ = false;
      compositor_->stop_embedder_imports();
      frames_line_ = "read-back frames: a GPU frame couldn't be imported (" +
                     u.why + ")";
      Log(frames_line_);
    }
    // Shown or dropped, it is presented: the compositor holds the view
    // until then. A view gone meanwhile is ignored by it.
    compositor_->view_presented(u.area, u.view);
  }
}

void Pages::PresentLater(int64_t area, uint32_t view) {
  {
    std::lock_guard<std::mutex> hold(shared_->lock);
    shared_->uploaded.push_back(Uploaded{area, view, false, ""});
  }
  QueuePresents(shared_);
}

void Pages::Unregister(OcPageTexture* texture) {
  TakePending(texture);
  fl_texture_registrar_unregister_texture(registrar_, FL_TEXTURE(texture));
  g_timeout_add(
      kTextureGraceMs,
      [](gpointer data) -> gboolean {
        g_object_unref(data);
        return G_SOURCE_REMOVE;
      },
      texture);
}

void Pages::TellPopups(int64_t area, const Page& page) {
  if (host_.popups == nullptr) return;
  std::vector<oc::PagePopup> list;
  for (uint32_t view : page.popup_order) {
    auto found = page.popups.find(view);
    if (found == page.popups.end()) continue;
    const Popup& p = found->second;
    // Not drawn before its first move says where.
    if (p.buffer.width <= 0 || p.buffer.height <= 0) continue;
    list.push_back(oc::PagePopup{fl_texture_get_id(FL_TEXTURE(p.texture)),
                                 p.buffer.x, p.buffer.y, p.buffer.width,
                                 p.buffer.height});
  }
  host_.popups(host_.data, area, list);
}

void Pages::OnViewAdded(void* data, int64_t area, uint32_t view, bool popup) {
  Pages* self = Of(data);
  Page* page = self->Find(area);
  // A window for a page closed meanwhile: nothing draws it.
  if (page == nullptr) return;
  if (!popup) {
    page->main_view = view;
    {
      std::lock_guard<std::mutex> hold(*page->main->lock);
      page->main->view = view;
    }
    self->UpdateKeyboard();
    return;
  }
  if (page->popups.count(view)) return;
  Popup p;
  p.texture = NewTexture(self->shared_, area, view);
  fl_texture_registrar_register_texture(self->registrar_,
                                        FL_TEXTURE(p.texture));
  page->popups[view] = p;
  page->popup_order.push_back(view);
}

void Pages::OnViewMoved(void* data, int64_t area, uint32_t view,
                        oc::ViewRect buffer, oc::ViewRect) {
  Pages* self = Of(data);
  Page* page = self->Find(area);
  if (page == nullptr) return;
  auto found = page->popups.find(view);
  if (found == page->popups.end()) return;
  Popup& p = found->second;
  if (p.buffer.x == buffer.x && p.buffer.y == buffer.y &&
      p.buffer.width == buffer.width && p.buffer.height == buffer.height)
    return;
  p.buffer = buffer;
  self->TellPopups(area, *page);
}

void Pages::OnViewRemoved(void* data, int64_t area, uint32_t view) {
  Pages* self = Of(data);
  Page* page = self->Find(area);
  if (page == nullptr) return;
  if (view == page->main_view) {
    // Unmapped: no more of its frames; the texture keeps the last one.
    page->main_view = 0;
    TakePending(page->main);
    {
      std::lock_guard<std::mutex> hold(*page->main->lock);
      page->main->view = 0;
    }
    self->UpdateKeyboard();  // closed, or its helper died: keys to the app
    return;
  }
  auto found = page->popups.find(view);
  if (found == page->popups.end()) return;
  self->Unregister(found->second.texture);
  page->popups.erase(found);
  auto& order = page->popup_order;
  order.erase(std::remove(order.begin(), order.end(), view), order.end());
  self->TellPopups(area, *page);
}

void Pages::OnFrame(void* data, std::shared_ptr<oc::Frame> frame) {
  Pages* self = Of(data);
  const int64_t area = frame->area;
  const uint32_t view = frame->view;
  if (self->kinds_seen_.find(frame->kind) == std::string::npos) {
    // What frames the helper sends (the dmabuf question of Task 3), once
    // per kind per run.
    self->kinds_seen_ += frame->kind + " ";
    self->Log("page frames arrive as " + frame->kind + " (" +
              (frame->has_pixels ? "pixels" : "a GPU buffer to import") + ")");
  }
  Page* page = self->Find(area);
  OcPageTexture* texture = nullptr;
  if (page != nullptr) {
    if (view != 0 && view == page->main_view) {
      page->drew = true;
      texture = page->main;
    } else {
      auto found = page->popups.find(view);
      if (found != page->popups.end()) texture = found->second.texture;
    }
  }
  // Nothing draws it (a page closed, a view gone) or the page is hidden:
  // given back at once, never drawn. The texture keeps its last frame.
  if (texture == nullptr || !page->visible) {
    self->PresentLater(area, view);
    return;
  }
  if (texture == page->main) {
    if (frame->has_pixels)
      page->last = frame;
    else
      page->last.reset();
  }
  std::shared_ptr<oc::Frame> replaced;
  {
    std::lock_guard<std::mutex> hold(*texture->lock);
    replaced.swap(*texture->pending);
    *texture->pending = std::move(frame);
  }
  // One the raster thread never took: given back, never drawn.
  if (replaced) self->PresentLater(replaced->area, replaced->view);
  fl_texture_registrar_mark_texture_frame_available(self->registrar_,
                                                    FL_TEXTURE(texture));
}

void Pages::OnClientGone(void*, int client_id) {
  // Every helper's stop ends its connection: the engine reports deaths
  // itself, from the helper's exit.
  g_debug("opencord web area: page compositor client %d gone", client_id);
}

void Pages::place(int64_t area, double width, double height, bool visible,
                  bool interactive) {
  Page* page = Find(area);
  if (page == nullptr || !compositor_) return;
  const int scale = Scale();
  auto side = [](double v) {
    if (!std::isfinite(v)) return 1;
    return static_cast<int>(std::clamp(std::lround(v), 1L, long{kMaxSide}));
  };
  const int w = side(width), h = side(height);
  if (!page->placed || w != page->width || h != page->height ||
      scale != page->scale) {
    page->placed = true;
    page->width = w;
    page->height = h;
    page->scale = scale;
    compositor_->set_size(area, w, h, scale);
  }
  if (page->visible && !visible) {
    // Hidden: its popups close, and a frame still waiting for the raster
    // thread (which won't draw a hidden page) is given back.
    compositor_->dismiss_popups(area);
    if (std::shared_ptr<oc::Frame> frame = TakePending(page->main))
      PresentLater(frame->area, frame->view);
  }
  page->visible = visible;
  page->interactive = interactive;
  UpdateKeyboard();
}

void Pages::focus(int64_t area) {
  Page* page = Find(area);
  if (page == nullptr) return;
  for (auto& [other, p] : pages_) p.wants_keys = other == area;
  // A floating page of another plugin may have the window's GTK focus.
  if (input_) input_->FocusView();
  UpdateKeyboard();
}

void Pages::blur(int64_t area) {
  if (Page* page = Find(area)) page->wants_keys = false;
  if (compositor_) compositor_->dismiss_popups(area);
  UpdateKeyboard();
}

// One page at most has the keyboard: the one with Flutter's focus, while
// it is shown, takes input and its window is mapped, and while the app's
// window takes keys. The rest of the time keys go to the app as before.
void Pages::UpdateKeyboard() {
  if (!input_) return;
  std::optional<int64_t> keys;
  if (input_->WindowTakesKeys()) {
    for (auto& [area, page] : pages_) {
      if (page.wants_keys && page.visible && page.interactive &&
          page.main_view != 0)
        keys = area;
    }
  }
  const std::optional<int64_t> before = input_->keyboard_area();
  input_->SetKeyboardArea(keys);
  if (keys && keys != before && host_.keyboard)
    host_.keyboard(host_.data, *keys);
}

// Presses and releases what changed between the bits held and `now`.
void Pages::Buttons(int64_t area, Page& page, int64_t now) {
  for (int64_t bit = 1; bit <= 0x10; bit <<= 1) {
    const bool was = (page.buttons & bit) != 0, is = (now & bit) != 0;
    const uint32_t button = oc::EvdevButton(bit);
    if (was != is && button != 0) compositor_->pointer_button(area, button, is);
  }
  page.buttons = now & 0x1f;
}

void Pages::pointer(int64_t area, const std::string& phase, double x, double y,
                    int64_t buttons, double dx, double dy) {
  Page* page = Find(area);
  if (page == nullptr || !compositor_ || !std::isfinite(x) ||
      !std::isfinite(y))
    return;
  if (phase == "leave") return compositor_->pointer_leave(area);
  if (phase == "panEnd") return compositor_->pointer_finger_stop(area);
  compositor_->pointer_motion(area, x, y);
  if (phase == "down" || phase == "move" || phase == "hover") {
    Buttons(area, *page, buttons);
  } else if (phase == "up" || phase == "cancel") {
    // `up` carries the bits still held (none for a touch or pen lift).
    Buttons(area, *page, phase == "cancel" ? 0 : buttons);
  } else if (phase == "scroll") {
    // Flutter's delta is in logical pixels, as the app scrolls its own
    // lists; the compositor's axis is in wl_pointer units (AxisUnits).
    compositor_->pointer_axis(area, oc::AxisUnits(dx, page->width),
                              oc::AxisUnits(dy, page->height));
  } else if (phase == "pan") {
    compositor_->pointer_finger_axis(area, dx, dy);
  }
}

bool Pages::snapshot(int64_t area, std::vector<uint8_t>* bgra, int* width,
                     int* height) {
  Page* page = Find(area);
  if (page == nullptr || !page->last) return false;
  const oc::Frame& f = *page->last;
  const size_t bytes = static_cast<size_t>(f.width) * f.height * 4;
  if (f.width <= 0 || f.height <= 0 || f.pixels.size() < bytes) return false;
  bgra->resize(bytes);
  const uint8_t* in = f.pixels.data();
  uint8_t* out = bgra->data();
  for (size_t i = 0; i < bytes; i += 4) {
    out[i] = in[i + 2];
    out[i + 1] = in[i + 1];
    out[i + 2] = in[i];
    out[i + 3] = in[i + 3];
  }
  *width = f.width;
  *height = f.height;
  return true;
}

void Pages::remove_page(int64_t area) {
  auto found = pages_.find(area);
  if (found == pages_.end()) return;
  Page& page = found->second;
  // Closed under a press: no release for it comes any more.
  if (compositor_) Buttons(area, page, 0);
  for (auto& [view, popup] : page.popups) Unregister(popup.texture);
  if (page.main != nullptr) Unregister(page.main);
  pages_.erase(found);
  UpdateKeyboard();  // closed, failed or floating: no keyboard left behind
}

void Pages::quit() {
  g_signal_handlers_disconnect_by_data(view_, this);
  // The window's key handlers go first: nothing is routed to a page now.
  input_.reset();
  if (engine_ == nullptr) return;
  std::vector<int> pids = remote_engine_helper_pids(engine_);
  // SIGTERM to each; the engine's SIGKILL timers won't run once the app's
  // loop has stopped, so this waits here, without the main loop, and
  // without reaping (WNOWAIT): GLib's child watch still reaps them.
  remote_engine_free(engine_);
  engine_ = nullptr;
  const gint64 end = g_get_monotonic_time() + kQuitWaitMs * 1000;
  for (int pid : pids) {
    while (true) {
      siginfo_t info = {};
      if (waitid(P_PID, pid, &info, WEXITED | WNOHANG | WNOWAIT) != 0 ||
          info.si_pid == pid)
        break;  // exited (or not ours to wait for)
      if (g_get_monotonic_time() >= end) {
        kill(pid, SIGKILL);
        break;
      }
      g_usleep(10 * 1000);
    }
  }
}

bool Pages::Start(const char* helper, const char* library, std::string* why) {
  // The compositor caps each client's descriptors, but the app keeps
  // others open beside them: the soft limit goes up to the hard one.
  struct rlimit files;
  if (getrlimit(RLIMIT_NOFILE, &files) == 0 && files.rlim_cur < files.rlim_max) {
    files.rlim_cur = files.rlim_max;
    setrlimit(RLIMIT_NOFILE, &files);
  }

  oc::Options options;
  const std::string flutter_node =
      oc::render_node_of_egl_display(oc::GdkEglDisplay(view_));
  std::string reason;
  if (!flutter_node.empty()) {
    options.gpu = true;
    options.render_node = flutter_node;
    options.embedder_imports = true;
  } else {
    // GPU buffers still come, read back on a node of the machine.
    std::vector<std::string> nodes = oc::render_nodes();
    options.gpu = !nodes.empty();
    if (!nodes.empty()) options.render_node = nodes[0];
    reason = "Flutter doesn't draw with EGL on a render node";
  }
  imports_ = options.embedder_imports;

  oc::Callbacks callbacks;
  callbacks.data = this;
  callbacks.view_added = OnViewAdded;
  callbacks.view_moved = OnViewMoved;
  callbacks.view_removed = OnViewRemoved;
  callbacks.frame = OnFrame;
  callbacks.client_gone = OnClientGone;
  callbacks.cursor = [](void* data, int64_t area, const uint8_t* rgba,
                        int width, int height, int hot_x, int hot_y,
                        int scale) {
    Pages* self = Of(data);
    if (self->input_)
      self->input_->Cursor(area, rgba, width, height, hot_x, hot_y, scale);
  };
  callbacks.selection_text = [](void* data, const char* text) {
    Pages* self = Of(data);
    if (self->input_) self->input_->SelectionText(text);
  };
  compositor_ = oc::Compositor::create(options, callbacks);
  if (!compositor_) {
    *why = "libwayland-server couldn't start";
    return false;
  }
  std::string gpu_why;
  if (!compositor_->gpu_buffers(&gpu_why)) {
    imports_ = false;
    reason = "no GPU buffers (" + gpu_why + "), shared memory only";
  } else if (!imports_) {
    reason += ", GPU buffers read back on " + options.render_node;
  }
  frames_line_ = imports_ ? "GPU frames" : "read-back frames: " + reason;
  g_signal_connect(view_, "notify::scale-factor", G_CALLBACK(OnScaleChanged),
                   this);

  input_ = std::make_unique<oc::HostInput>(
      view_, compositor_.get(), [this] { UpdateKeyboard(); },
      [this](const std::string& line) { Log(line); });

  engine_ = remote_engine_new(compositor_.get(), helper, library);
  if (engine_ == nullptr) {
    *why = "another page engine is running";
    return false;
  }
  RemoteEngineHooks hooks;
  hooks.data = this;
  hooks.created = [](void* data, int64_t area) {
    Pages* self = Of(data);
    if (self->host_.created) self->host_.created(self->host_.data, area);
  };
  hooks.failed = [](void* data, int64_t area, const char* reason, int signal) {
    Pages* self = Of(data);
    Page* page = self->Find(area);
    const bool drew = page != nullptr && page->drew;
    if (self->host_.failed)
      self->host_.failed(self->host_.data, area, reason, signal, drew);
  };
  hooks.web_process_ended = [](void* data, int64_t area, int reason) {
    Pages* self = Of(data);
    if (self->host_.web_process_ended)
      self->host_.web_process_ended(self->host_.data, area, reason);
  };
  hooks.released = [](void* data, const char* dir) {
    Pages* self = Of(data);
    if (self->host_.released) self->host_.released(self->host_.data, dir);
  };
  remote_engine_set_hooks(engine_, hooks);
  return true;
}

}  // namespace

extern "C" __attribute__((visibility("default"))) oc::TexturePages*
oc_texture_pages_new(FlView* view,
                     FlTextureRegistrar* registrar,
                     const char* helper_path,
                     const char* library_path,
                     const oc::TexturePagesHost* host,
                     char** error) {
  auto fail = [&](const std::string& why) -> oc::TexturePages* {
    if (error != nullptr) *error = g_strdup(why.c_str());
    return nullptr;
  };
  if (view == nullptr || registrar == nullptr || host == nullptr ||
      helper_path == nullptr || library_path == nullptr)
    return fail("missing arguments");
  auto pages = std::make_unique<Pages>(view, registrar, *host);
  std::string why;
  if (!pages->Start(helper_path, library_path, &why)) return fail(why);
  return pages.release();
}
