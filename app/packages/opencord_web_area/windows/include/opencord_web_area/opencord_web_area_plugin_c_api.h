#ifndef FLUTTER_PLUGIN_OPENCORD_WEB_AREA_PLUGIN_C_API_H_
#define FLUTTER_PLUGIN_OPENCORD_WEB_AREA_PLUGIN_C_API_H_

#include <flutter_plugin_registrar.h>

#ifdef FLUTTER_PLUGIN_IMPL
#define FLUTTER_PLUGIN_EXPORT __declspec(dllexport)
#else
#define FLUTTER_PLUGIN_EXPORT __declspec(dllimport)
#endif

#if defined(__cplusplus)
extern "C" {
#endif

// The `opencord/web_area` channel on Windows (web apps plan Task 6).
FLUTTER_PLUGIN_EXPORT void OpencordWebAreaPluginCApiRegisterWithRegistrar(
    FlutterDesktopPluginRegistrarRef registrar);

#if defined(__cplusplus)
}  // extern "C"
#endif

#endif  // FLUTTER_PLUGIN_OPENCORD_WEB_AREA_PLUGIN_C_API_H_
