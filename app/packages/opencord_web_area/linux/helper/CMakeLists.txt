# The page helper (oc_web_helper.cc): GTK on Wayland only, the page library
# loaded with dlopen. Never linked against WebKitGTK. The control channel's
# source is compiled in (not the oc_control library, which the tests build
# with sanitizers).
find_package(PkgConfig REQUIRED)
pkg_check_modules(OC_HELPER_DEPS REQUIRED IMPORTED_TARGET gtk+-3.0)
add_executable(opencord_web_helper oc_web_helper.cc ../control/oc_control.cc)
target_include_directories(opencord_web_helper PRIVATE
  "${CMAKE_CURRENT_SOURCE_DIR}/.." "${CMAKE_CURRENT_SOURCE_DIR}/../control")
target_compile_features(opencord_web_helper PRIVATE cxx_std_17)
target_compile_options(opencord_web_helper PRIVATE -Wall -Werror)
target_link_libraries(opencord_web_helper PRIVATE PkgConfig::OC_HELPER_DEPS
  ${CMAKE_DL_LIBS})
