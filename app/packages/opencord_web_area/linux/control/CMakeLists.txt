# The control channel between the app and a page helper (oc_control.h), a
# static library: the remote engine's half. The helper compiles the same
# source into itself (helper/CMakeLists.txt).
find_package(PkgConfig REQUIRED)
pkg_check_modules(OC_CONTROL_DEPS REQUIRED IMPORTED_TARGET glib-2.0)
add_library(oc_control STATIC oc_control.cc)
target_include_directories(oc_control PUBLIC "${CMAKE_CURRENT_SOURCE_DIR}")
target_compile_features(oc_control PUBLIC cxx_std_17)
target_compile_options(oc_control PRIVATE -Wall -Werror)
set_target_properties(oc_control PROPERTIES
  POSITION_INDEPENDENT_CODE ON CXX_VISIBILITY_PRESET hidden)
target_link_libraries(oc_control PUBLIC PkgConfig::OC_CONTROL_DEPS)
