cmake_minimum_required(VERSION 3.10)
set(PROJECT_NAME "opencord_web_area")
project(${PROJECT_NAME} LANGUAGES CXX)

cmake_policy(VERSION 3.10...3.24)

# The Flutter plugin: GTK only. It loads the WebKitGTK library below at
# run time, so the app starts where WebKitGTK isn't installed (web apps
# plan Task 5).
set(PLUGIN_NAME "${PROJECT_NAME}_plugin")
add_library(${PLUGIN_NAME} SHARED "opencord_web_area_plugin.cc"
  "plugin_inside.cc")
apply_standard_settings(${PLUGIN_NAME})
set_target_properties(${PLUGIN_NAME} PROPERTIES CXX_VISIBILITY_PRESET hidden)
target_compile_definitions(${PLUGIN_NAME} PRIVATE FLUTTER_PLUGIN_IMPL)
target_include_directories(${PLUGIN_NAME} INTERFACE
  "${CMAKE_CURRENT_SOURCE_DIR}/include")
target_link_libraries(${PLUGIN_NAME} PRIVATE flutter PkgConfig::GTK
  ${CMAKE_DL_LIBS})

# The Wayland compositor for plugin pages drawn inside the app (Linux
# compositor pages plan), a static library, linked into the pages module.
# Its tests: tests/compositor/run.sh (-DOC_BUILD_COMPOSITOR_TESTS=ON).
set(OC_BUNDLED "")
add_subdirectory(compositor)
if(OC_COMPOSITOR_FOUND)
  # The control channel and the remote engine (static), and the page
  # helper, installed in the bundle as
  # lib/opencord_web_area/opencord_web_helper.
  add_subdirectory(control)
  add_subdirectory(remote)
  add_subdirectory(helper)
  add_dependencies(${PLUGIN_NAME} opencord_web_helper)
  install(TARGETS opencord_web_helper
    RUNTIME DESTINATION "lib/opencord_web_area" COMPONENT Runtime)

  # Pages drawn inside Flutter (texture_page.h): the compositor, the remote
  # engine and the textures, in a module beside the plugin that the plugin
  # loads with dlopen. Linked into the plugin, libwayland-server, libgbm and
  # libdrm would be needed to load it, and a system without one couldn't
  # start the app at all; loaded, a missing one is a reason in the settings
  # row and the pages float as before.
  set(PAGES_LIBRARY "${PROJECT_NAME}_pages")
  add_library(${PAGES_LIBRARY} MODULE "texture_page.cc"
    "texture_page_import.cc" "texture_page_input.cc" "texture_page_keymap.cc")
  apply_standard_settings(${PAGES_LIBRARY})
  set_target_properties(${PAGES_LIBRARY} PROPERTIES
    CXX_VISIBILITY_PRESET hidden PREFIX "lib")
  target_include_directories(${PAGES_LIBRARY} PRIVATE
    "${CMAKE_CURRENT_SOURCE_DIR}")
  target_link_libraries(${PAGES_LIBRARY} PRIVATE flutter PkgConfig::GTK
    oc_remote_engine)
  # The host's keymap and key repeat (texture_page_keymap.h): from the seat
  # on Wayland, from the server on X11. GTK loads both libraries already.
  find_package(PkgConfig REQUIRED)
  pkg_check_modules(OC_HOST_WAYLAND IMPORTED_TARGET wayland-client)
  if(OC_HOST_WAYLAND_FOUND)
    target_sources(${PAGES_LIBRARY} PRIVATE "host_wayland_keyboard.cc")
    target_link_libraries(${PAGES_LIBRARY} PRIVATE PkgConfig::OC_HOST_WAYLAND)
    target_compile_definitions(${PAGES_LIBRARY} PRIVATE OC_HOST_WAYLAND=1)
  endif()
  pkg_check_modules(OC_HOST_X11 IMPORTED_TARGET x11)
  if(OC_HOST_X11_FOUND)
    target_link_libraries(${PAGES_LIBRARY} PRIVATE PkgConfig::OC_HOST_X11)
    target_compile_definitions(${PAGES_LIBRARY} PRIVATE OC_HOST_X11=1)
    # The server's own keymap (xmodmap's changes too); without it, the
    # keymap its rules names give. Headers only: the libraries are loaded
    # on first use, as this library is loaded on Wayland too, where they
    # need not be installed.
    pkg_check_modules(OC_HOST_XKB_X11 xkbcommon-x11 x11-xcb)
    if(OC_HOST_XKB_X11_FOUND)
      target_include_directories(${PAGES_LIBRARY} PRIVATE
        ${OC_HOST_XKB_X11_INCLUDE_DIRS})
      target_link_libraries(${PAGES_LIBRARY} PRIVATE ${CMAKE_DL_LIBS})
      target_compile_definitions(${PAGES_LIBRARY} PRIVATE OC_HOST_XKB_X11=1)
    endif()
  endif()
  target_compile_definitions(${PLUGIN_NAME} PRIVATE OC_TEXTURE_PAGES=1)
  add_dependencies(${PLUGIN_NAME} ${PAGES_LIBRARY})
  list(APPEND OC_BUNDLED "$<TARGET_FILE:${PAGES_LIBRARY}>")
endif()

# The WebKitGTK library, beside the plugin in the bundle's lib/.
find_package(PkgConfig REQUIRED)
pkg_check_modules(WEBKIT IMPORTED_TARGET webkit2gtk-4.1)
if(WEBKIT_FOUND)
  set(WEBKIT_LIBRARY "${PROJECT_NAME}_webkit")
  add_library(${WEBKIT_LIBRARY} SHARED "webkit/oc_webkit.cc")
  apply_standard_settings(${WEBKIT_LIBRARY})
  set_target_properties(${WEBKIT_LIBRARY} PROPERTIES
    CXX_VISIBILITY_PRESET hidden)
  # The 4.1 API's message results are deprecated in later WebKitGTK.
  target_compile_options(${WEBKIT_LIBRARY} PRIVATE
    -Wno-deprecated-declarations)
  target_link_libraries(${WEBKIT_LIBRARY} PRIVATE PkgConfig::WEBKIT
    PkgConfig::GTK)
  list(APPEND OC_BUNDLED "$<TARGET_FILE:${WEBKIT_LIBRARY}>")

  # The web process extension that lets media elements play a plugin's
  # files. WebKit loads every library in the directory it is given, so it
  # has one of its own under the bundle's lib/.
  pkg_check_modules(MEDIA_EXTENSION IMPORTED_TARGET
    webkit2gtk-web-extension-4.1 gstreamer-1.0)
  if(MEDIA_EXTENSION_FOUND)
    set(MEDIA_LIBRARY "${PROJECT_NAME}_media")
    add_library(${MEDIA_LIBRARY} MODULE "media/oc_media.cc")
    apply_standard_settings(${MEDIA_LIBRARY})
    set_target_properties(${MEDIA_LIBRARY} PROPERTIES
      CXX_VISIBILITY_PRESET hidden)
    target_compile_options(${MEDIA_LIBRARY} PRIVATE
      -Wno-deprecated-declarations)
    target_link_libraries(${MEDIA_LIBRARY} PRIVATE
      PkgConfig::MEDIA_EXTENSION)
    # The plugin loads it from here, so it's built before the app is.
    add_dependencies(${PLUGIN_NAME} ${MEDIA_LIBRARY})
    install(TARGETS ${MEDIA_LIBRARY}
      LIBRARY DESTINATION "lib/opencord_web_extensions" COMPONENT Runtime)
  else()
    message(WARNING
      "gstreamer-1.0 wasn't found: plugin pages can't play their own media")
  endif()
else()
  message(WARNING
    "webkit2gtk-4.1 wasn't found: plugin pages will say WebKitGTK is missing")
endif()
set(opencord_web_area_bundled_libraries "${OC_BUNDLED}" PARENT_SCOPE)
