# The remote engine (oc_remote_engine.h): an OcWebApi table over the control
# channel, one page helper per storage directory. A static library for the
# plugin; needs oc_compositor and oc_control.
find_package(PkgConfig REQUIRED)
pkg_check_modules(OC_REMOTE_DEPS REQUIRED IMPORTED_TARGET gtk+-3.0 gio-2.0)
add_library(oc_remote_engine STATIC oc_remote_engine.cc)
target_include_directories(oc_remote_engine PUBLIC
  "${CMAKE_CURRENT_SOURCE_DIR}" "${CMAKE_CURRENT_SOURCE_DIR}/..")
target_compile_options(oc_remote_engine PRIVATE -Wall -Werror)
set_target_properties(oc_remote_engine PROPERTIES
  POSITION_INDEPENDENT_CODE ON CXX_VISIBILITY_PRESET hidden)
target_link_libraries(oc_remote_engine PUBLIC oc_compositor oc_control
  PkgConfig::OC_REMOTE_DEPS)
