# The plugin pages' Wayland compositor (docs/superpowers/plans/
# 2026-12-11-linux-compositor-pages.md), a static library.
#
# Built from the plugin's CMakeLists.txt with the app, or on its own with
# its tests by tests/compositor/run.sh:
#   cmake -S <this dir> -B <build> -DOC_BUILD_COMPOSITOR_TESTS=ON
cmake_minimum_required(VERSION 3.10)
if(CMAKE_SOURCE_DIR STREQUAL CMAKE_CURRENT_SOURCE_DIR)
  project(oc_compositor LANGUAGES C CXX)
else()
  # The protocol code wayland-scanner writes is C.
  enable_language(C)
endif()

option(OC_BUILD_COMPOSITOR_TESTS "Build the compositor's tests" OFF)
option(OC_COMPOSITOR_SANITIZE
  "Build the tests and the library with AddressSanitizer and UBSan" ON)

find_package(PkgConfig REQUIRED)
pkg_check_modules(OC_COMPOSITOR_DEPS IMPORTED_TARGET
  wayland-server xkbcommon glib-2.0 gio-2.0 gio-unix-2.0 epoxy gbm libdrm)
find_program(OC_WAYLAND_SCANNER wayland-scanner)
if(NOT OC_COMPOSITOR_DEPS_FOUND OR NOT OC_WAYLAND_SCANNER)
  message(WARNING "libwayland-server, xkbcommon, epoxy, gbm, libdrm or "
    "wayland-scanner wasn't found: the plugin page compositor isn't built")
  set(OC_COMPOSITOR_FOUND FALSE)
  if(NOT CMAKE_SOURCE_DIR STREQUAL CMAKE_CURRENT_SOURCE_DIR)
    set(OC_COMPOSITOR_FOUND FALSE PARENT_SCOPE)
  endif()
  return()
endif()
if(NOT CMAKE_SOURCE_DIR STREQUAL CMAKE_CURRENT_SOURCE_DIR)
  set(OC_COMPOSITOR_FOUND TRUE PARENT_SCOPE)
endif()

# The protocol XML is kept here, so the distribution's wayland-protocols
# version doesn't matter; the scanner's output is generated, never kept.
set(OC_PROTOCOL_DIR "${CMAKE_CURRENT_SOURCE_DIR}/protocols")
set(OC_GENERATED_DIR "${CMAKE_CURRENT_BINARY_DIR}/generated")
file(MAKE_DIRECTORY "${OC_GENERATED_DIR}")

# oc_protocol(<name> <server|client> <out var>): the header for that side and
# the protocol's interface code.
function(oc_protocol name side out)
  set(xml "${OC_PROTOCOL_DIR}/${name}.xml")
  set(header "${OC_GENERATED_DIR}/${name}-${side}-protocol.h")
  set(code "${OC_GENERATED_DIR}/${name}-${side}-protocol.c")
  add_custom_command(OUTPUT "${header}"
    COMMAND "${OC_WAYLAND_SCANNER}" ${side}-header "${xml}" "${header}"
    DEPENDS "${xml}" VERBATIM)
  add_custom_command(OUTPUT "${code}"
    COMMAND "${OC_WAYLAND_SCANNER}" private-code "${xml}" "${code}"
    DEPENDS "${xml}" VERBATIM)
  set(${out} "${header}" "${code}" PARENT_SCOPE)
endfunction()

oc_protocol(xdg-shell server OC_XDG_SERVER)
oc_protocol(text-input-unstable-v3 server OC_TEXT_INPUT_SERVER)
oc_protocol(linux-dmabuf-v1 server OC_DMABUF_SERVER)

add_library(oc_compositor STATIC
  oc_compositor.cc oc_xdg_shell.cc oc_frames.cc oc_shm.cc oc_seat.cc
  oc_dmabuf.cc oc_gpu.cc
  ${OC_XDG_SERVER} ${OC_TEXT_INPUT_SERVER} ${OC_DMABUF_SERVER})
target_include_directories(oc_compositor
  PUBLIC "${CMAKE_CURRENT_SOURCE_DIR}"
  PRIVATE "${OC_GENERATED_DIR}")
target_compile_features(oc_compositor PUBLIC cxx_std_17)
# As strict as the plugin it will be linked into (apply_standard_settings).
target_compile_options(oc_compositor PRIVATE -Wall -Werror)
set_target_properties(oc_compositor PROPERTIES
  POSITION_INDEPENDENT_CODE ON CXX_VISIBILITY_PRESET hidden)
target_link_libraries(oc_compositor PUBLIC PkgConfig::OC_COMPOSITOR_DEPS)

if(OC_BUILD_COMPOSITOR_TESTS)
  pkg_check_modules(OC_TEST_CLIENT_DEPS REQUIRED IMPORTED_TARGET
    gtk+-3.0 webkit2gtk-4.1)
  pkg_check_modules(OC_HOSTILE_DEPS REQUIRED IMPORTED_TARGET wayland-client)
  oc_protocol(xdg-shell client OC_XDG_CLIENT)
  oc_protocol(linux-dmabuf-v1 client OC_DMABUF_CLIENT)

  # The well-behaved client: GTK 3 + WebKitGTK pages.
  add_executable(oc_compositor_test_client test/test_client.c)
  target_compile_options(oc_compositor_test_client PRIVATE
    -Wall -Werror -Wno-deprecated-declarations)
  target_link_libraries(oc_compositor_test_client PRIVATE
    PkgConfig::OC_TEST_CLIENT_DEPS)

  # The hostile client: plain libwayland-client, with the app's host
  # keyboard (../host_wayland_keyboard.h) beside its pages.
  add_executable(oc_compositor_hostile_client
    test/hostile_client.c ${OC_XDG_CLIENT} test/host_keyboard_shim.cc
    ../host_wayland_keyboard.cc)
  target_include_directories(oc_compositor_hostile_client PRIVATE
    "${OC_GENERATED_DIR}")
  target_compile_options(oc_compositor_hostile_client PRIVATE -Wall -Werror)
  target_link_libraries(oc_compositor_hostile_client PRIVATE
    PkgConfig::OC_HOSTILE_DEPS)

  # The GPU client: dmabuf pages made with GBM, well-behaved or hostile.
  pkg_check_modules(OC_GPU_CLIENT_DEPS REQUIRED IMPORTED_TARGET
    wayland-client gbm libdrm)
  add_executable(oc_compositor_gpu_client
    test/gpu_client.c ${OC_XDG_CLIENT} ${OC_DMABUF_CLIENT})
  target_include_directories(oc_compositor_gpu_client PRIVATE
    "${OC_GENERATED_DIR}")
  target_compile_options(oc_compositor_gpu_client PRIVATE -Wall -Werror)
  target_link_libraries(oc_compositor_gpu_client PRIVATE
    PkgConfig::OC_GPU_CLIENT_DEPS)

  # The library's test switches (OC_TEST_* in oc_gpu.cc); never in the app.
  target_compile_definitions(oc_compositor PRIVATE OC_COMPOSITOR_TESTING)

  # The remote engine's tests (Task 3): the control channel and the engine
  # in the test binary, the real helper and the real page library beside it.
  set(OC_LINUX_DIR "${CMAKE_CURRENT_SOURCE_DIR}/..")
  add_subdirectory("${OC_LINUX_DIR}/control" control)
  add_subdirectory("${OC_LINUX_DIR}/remote" remote)
  add_subdirectory("${OC_LINUX_DIR}/helper" helper)
  add_library(oc_test_webkit SHARED "${OC_LINUX_DIR}/webkit/oc_webkit.cc")
  target_compile_options(oc_test_webkit PRIVATE -Wno-deprecated-declarations)
  set_target_properties(oc_test_webkit PROPERTIES CXX_VISIBILITY_PRESET hidden)
  target_link_libraries(oc_test_webkit PRIVATE PkgConfig::OC_TEST_CLIENT_DEPS)
  # A helper whose web content has taken it over: plain C, no GTK.
  add_executable(oc_hostile_helper test/hostile_helper.c)
  target_compile_options(oc_hostile_helper PRIVATE -Wall -Werror)

  add_executable(oc_compositor_test test/compositor_test.cc test/gpu_test.cc
    test/remote_test.cc)
  target_compile_options(oc_compositor_test PRIVATE -Wall -Werror)
  target_compile_definitions(oc_compositor_test PRIVATE
    "OC_TEST_CLIENT=\"$<TARGET_FILE:oc_compositor_test_client>\""
    "OC_HOSTILE_CLIENT=\"$<TARGET_FILE:oc_compositor_hostile_client>\""
    "OC_GPU_CLIENT=\"$<TARGET_FILE:oc_compositor_gpu_client>\""
    "OC_WEB_HELPER=\"$<TARGET_FILE:opencord_web_helper>\""
    "OC_WEB_LIBRARY=\"$<TARGET_FILE:oc_test_webkit>\""
    "OC_HOSTILE_HELPER=\"$<TARGET_FILE:oc_hostile_helper>\""
    "OC_TEST_PAGE=\"${CMAKE_CURRENT_SOURCE_DIR}/test/page.html\"")
  target_link_libraries(oc_compositor_test PRIVATE oc_compositor
    oc_remote_engine)
  add_dependencies(oc_compositor_test oc_compositor_test_client
    oc_compositor_hostile_client oc_compositor_gpu_client opencord_web_helper
    oc_test_webkit oc_hostile_helper)

  if(OC_COMPOSITOR_SANITIZE)
    set(OC_SANITIZE -fsanitize=address,undefined -fno-omit-frame-pointer
      -fno-sanitize-recover=undefined)
    target_compile_options(oc_compositor PRIVATE ${OC_SANITIZE})
    target_compile_options(oc_control PRIVATE ${OC_SANITIZE})
    target_compile_options(oc_remote_engine PRIVATE ${OC_SANITIZE})
    target_compile_options(oc_compositor_test PRIVATE ${OC_SANITIZE})
    target_link_libraries(oc_compositor_test PRIVATE ${OC_SANITIZE})
  endif()
endif()
