#ifndef FLUTTER_PLUGIN_OPENCORD_WEB_AREA_PLUGIN_H_
#define FLUTTER_PLUGIN_OPENCORD_WEB_AREA_PLUGIN_H_

#include <flutter_linux/flutter_linux.h>

G_BEGIN_DECLS

#ifdef FLUTTER_PLUGIN_IMPL
#define FLUTTER_PLUGIN_EXPORT __attribute__((visibility("default")))
#else
#define FLUTTER_PLUGIN_EXPORT
#endif

// The `opencord/web_area` channel on Linux (web apps plan Task 5).
G_DECLARE_FINAL_TYPE(OpencordWebAreaPlugin, opencord_web_area_plugin,
                     OPENCORD_WEB_AREA, PLUGIN, GObject)

FLUTTER_PLUGIN_EXPORT void opencord_web_area_plugin_register_with_registrar(
    FlPluginRegistrar* registrar);

G_END_DECLS

#endif  // FLUTTER_PLUGIN_OPENCORD_WEB_AREA_PLUGIN_H_
