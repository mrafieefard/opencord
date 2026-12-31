cmake_minimum_required(VERSION 3.14)
set(PROJECT_NAME "opencord_web_area")
project(${PROJECT_NAME} LANGUAGES CXX)

cmake_policy(VERSION 3.14...3.25)

# The WebView2 SDK, pinned and checked (web apps plan Task 6). The static
# loader goes into the plugin, so no WebView2Loader.dll ships; the runtime
# itself is the system's (Evergreen).
set(WEBVIEW2_VERSION "1.0.2903.40")
set(WEBVIEW2_SHA256
  "ef128016dd1e51c59178c827ed5b8aa3322c57afa8675d930f8109505542ad74")
set(WEBVIEW2_DIR "${CMAKE_BINARY_DIR}/webview2-${WEBVIEW2_VERSION}")
if(NOT EXISTS "${WEBVIEW2_DIR}/build/native/include/WebView2.h")
  set(WEBVIEW2_ZIP "${CMAKE_BINARY_DIR}/webview2-${WEBVIEW2_VERSION}.zip")
  file(DOWNLOAD
    "https://www.nuget.org/api/v2/package/Microsoft.Web.WebView2/${WEBVIEW2_VERSION}"
    "${WEBVIEW2_ZIP}"
    EXPECTED_HASH SHA256=${WEBVIEW2_SHA256}
    TLS_VERIFY ON)
  file(ARCHIVE_EXTRACT INPUT "${WEBVIEW2_ZIP}" DESTINATION "${WEBVIEW2_DIR}")
endif()

set(PLUGIN_NAME "${PROJECT_NAME}_plugin")
add_library(${PLUGIN_NAME} SHARED
  "include/opencord_web_area/opencord_web_area_plugin_c_api.h"
  "opencord_web_area_plugin.cpp"
  "capture.h"
  "capture.cpp"
)
apply_standard_settings(${PLUGIN_NAME})
set_target_properties(${PLUGIN_NAME} PROPERTIES CXX_VISIBILITY_PRESET hidden)
target_compile_definitions(${PLUGIN_NAME} PRIVATE FLUTTER_PLUGIN_IMPL)
target_include_directories(${PLUGIN_NAME} INTERFACE
  "${CMAKE_CURRENT_SOURCE_DIR}/include")
target_include_directories(${PLUGIN_NAME} PRIVATE
  "${WEBVIEW2_DIR}/build/native/include")
target_link_libraries(${PLUGIN_NAME} PRIVATE flutter flutter_wrapper_plugin
  "${WEBVIEW2_DIR}/build/native/x64/WebView2LoaderStatic.lib"
  shlwapi.lib version.lib gdi32.lib
  # The page in a Flutter texture (plugin pages plan Task 11): Direct3D,
  # Windows Runtime activation and the compositor's dispatcher queue.
  d3d11.lib dxgi.lib runtimeobject.lib CoreMessaging.lib
  # Files dropped on a page in a texture, handed over as a shell data object.
  shell32.lib ole32.lib)

set(opencord_web_area_bundled_libraries "" PARENT_SCOPE)
