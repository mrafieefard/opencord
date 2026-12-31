// The EGLImage import of a GPU frame (texture_page_import.h).

#include "texture_page_import.h"

#include <drm_fourcc.h>
#include <epoxy/egl.h>

#include <cstdio>
#include <vector>

#include "oc_compositor.h"

namespace oc {

namespace {

std::string Failed(const char* call, unsigned error) {
  char text[64];
  snprintf(text, sizeof(text), "%s failed (0x%x)", call, error);
  return text;
}

}  // namespace

// Binds `buffer` to `name` as an EGLImage on the current (Flutter's)
// display; false with `*why`, and then `name` may have lost its storage.
bool ImportDmabuf(const oc::Dmabuf& b, GLuint name, std::string* why) {
  EGLDisplay display = eglGetCurrentDisplay();
  if (display == EGL_NO_DISPLAY) {
    *why = "Flutter's context isn't EGL";
    return false;
  }
  static const EGLAttrib kFd[] = {
      EGL_DMA_BUF_PLANE0_FD_EXT, EGL_DMA_BUF_PLANE1_FD_EXT,
      EGL_DMA_BUF_PLANE2_FD_EXT, EGL_DMA_BUF_PLANE3_FD_EXT};
  static const EGLAttrib kOffset[] = {
      EGL_DMA_BUF_PLANE0_OFFSET_EXT, EGL_DMA_BUF_PLANE1_OFFSET_EXT,
      EGL_DMA_BUF_PLANE2_OFFSET_EXT, EGL_DMA_BUF_PLANE3_OFFSET_EXT};
  static const EGLAttrib kPitch[] = {
      EGL_DMA_BUF_PLANE0_PITCH_EXT, EGL_DMA_BUF_PLANE1_PITCH_EXT,
      EGL_DMA_BUF_PLANE2_PITCH_EXT, EGL_DMA_BUF_PLANE3_PITCH_EXT};
  static const EGLAttrib kLo[] = {
      EGL_DMA_BUF_PLANE0_MODIFIER_LO_EXT, EGL_DMA_BUF_PLANE1_MODIFIER_LO_EXT,
      EGL_DMA_BUF_PLANE2_MODIFIER_LO_EXT, EGL_DMA_BUF_PLANE3_MODIFIER_LO_EXT};
  static const EGLAttrib kHi[] = {
      EGL_DMA_BUF_PLANE0_MODIFIER_HI_EXT, EGL_DMA_BUF_PLANE1_MODIFIER_HI_EXT,
      EGL_DMA_BUF_PLANE2_MODIFIER_HI_EXT, EGL_DMA_BUF_PLANE3_MODIFIER_HI_EXT};
  std::vector<EGLAttrib> a = {EGL_WIDTH, b.width, EGL_HEIGHT, b.height,
                              EGL_LINUX_DRM_FOURCC_EXT,
                              static_cast<EGLAttrib>(b.format)};
  for (int i = 0; i < b.n_planes && i < 4; i++) {
    a.insert(a.end(), {kFd[i], b.fds[i], kOffset[i],
                       static_cast<EGLAttrib>(b.offsets[i]), kPitch[i],
                       static_cast<EGLAttrib>(b.strides[i])});
    if (b.modifier != DRM_FORMAT_MOD_INVALID)
      a.insert(a.end(),
               {kLo[i], static_cast<EGLAttrib>(b.modifier & 0xffffffff),
                kHi[i], static_cast<EGLAttrib>(b.modifier >> 32)});
  }
  a.push_back(EGL_NONE);
  EGLImage image = eglCreateImage(display, EGL_NO_CONTEXT,
                                  EGL_LINUX_DMA_BUF_EXT, nullptr, a.data());
  if (image == EGL_NO_IMAGE) {
    *why = Failed("eglCreateImage", static_cast<unsigned>(eglGetError()));
    return false;
  }
  glBindTexture(GL_TEXTURE_2D, name);
  // Errors left from before aren't this image's. Bounded: a lost context may
  // answer with an error for ever.
  for (int i = 0; i < 16 && glGetError() != GL_NO_ERROR; i++) {
  }
  glEGLImageTargetTexture2DOES(GL_TEXTURE_2D, image);
  const GLenum error = glGetError();
  eglDestroyImage(display, image);
  if (error != GL_NO_ERROR) {
    *why = Failed("glEGLImageTargetTexture2DOES", error);
    return false;
  }
  return true;
}

void* GdkEglDisplay(FlView* view) {
  GdkWindow* window = gtk_widget_get_window(GTK_WIDGET(view));
  if (window == nullptr) return EGL_NO_DISPLAY;
  GdkGLContext* before = gdk_gl_context_get_current();
  GError* error = nullptr;
  GdkGLContext* context = gdk_window_create_gl_context(window, &error);
  EGLDisplay display = EGL_NO_DISPLAY;
  if (context != nullptr && gdk_gl_context_realize(context, &error)) {
    gdk_gl_context_make_current(context);
    display = eglGetCurrentDisplay();
  }
  if (error != nullptr) g_error_free(error);
  if (before != nullptr)
    gdk_gl_context_make_current(before);
  else
    gdk_gl_context_clear_current();
  if (context != nullptr) g_object_unref(context);
  return display;
}

}  // namespace oc
