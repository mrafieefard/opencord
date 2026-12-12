// The EGLImage import of a GPU frame into the current GL context, for the
// pages drawn inside Flutter (texture_page.cc). Raster thread only.

#ifndef OPENCORD_WEB_AREA_TEXTURE_PAGE_IMPORT_H_
#define OPENCORD_WEB_AREA_TEXTURE_PAGE_IMPORT_H_

#include <epoxy/gl.h>

#include <string>

namespace oc {

struct Dmabuf;

// Binds `buffer` to `name` as an EGLImage on the current (Flutter's)
// display; false with `*why`.
bool ImportDmabuf(const Dmabuf& buffer, GLuint name, std::string* why);

}  // namespace oc

#endif  // OPENCORD_WEB_AREA_TEXTURE_PAGE_IMPORT_H_
