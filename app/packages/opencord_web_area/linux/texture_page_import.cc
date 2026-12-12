// The EGLImage import of a GPU frame (texture_page_import.h).

#include "texture_page_import.h"

#include <drm_fourcc.h>
#include <epoxy/egl.h>

#include <vector>

#include "oc_compositor.h"

namespace oc {

// Binds `buffer` to `name` as an EGLImage on the current (Flutter's)
// display; false with `*why`.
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
    *why = "eglCreateImage failed (0x" +
           std::to_string(static_cast<unsigned>(eglGetError())) + ")";
    return false;
  }
  glBindTexture(GL_TEXTURE_2D, name);
  glEGLImageTargetTexture2DOES(GL_TEXTURE_2D, image);
  eglDestroyImage(display, image);
  return true;
}

}  // namespace oc
