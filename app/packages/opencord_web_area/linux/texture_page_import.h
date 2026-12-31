// The EGLImage import of a GPU frame into the current GL context, for the
// pages drawn inside Flutter (texture_page.cc). Raster thread only, except
// GdkEglDisplay (main thread).

#ifndef OPENCORD_WEB_AREA_TEXTURE_PAGE_IMPORT_H_
#define OPENCORD_WEB_AREA_TEXTURE_PAGE_IMPORT_H_

#include <epoxy/gl.h>
#include <flutter_linux/flutter_linux.h>

#include <string>

namespace oc {

struct Dmabuf;

// Binds `buffer` to `name` as an EGLImage on the current (Flutter's)
// display; false with `*why`, and then `name` may have lost its storage.
bool ImportDmabuf(const Dmabuf& buffer, GLuint name, std::string* why);

// GDK's EGL display (Flutter draws with a GdkGLContext of its view's
// window), as a context of that window makes it current here; null (no
// display) on GLX.
void* GdkEglDisplay(FlView* view);

}  // namespace oc

#endif  // OPENCORD_WEB_AREA_TEXTURE_PAGE_IMPORT_H_
