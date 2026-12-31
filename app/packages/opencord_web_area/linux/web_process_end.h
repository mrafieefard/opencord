// Why WebKit says a page's web process ended. The page library's
// `process_gone` doesn't carry it (oc_web_abi.h), so it is read from the
// view's own `web-process-terminated` signal by an emission hook, which GLib
// runs before the library's handler: the reason is there when `process_gone`
// comes. For the two that load the library and never link WebKitGTK: the
// plugin and the page helper. GTK main thread only.
#pragma once

#include <glib-object.h>

namespace oc {

// WebKitWebProcessTerminationReason's values, or no reason known.
constexpr int kWebProcessCrashed = 0;
constexpr int kWebProcessOverMemory = 1;
constexpr int kWebProcessEndUnknown = -1;

inline int g_web_process_end = kWebProcessEndUnknown;

// Call it once a view has been made: the signal exists from then on.
inline void watch_web_process_ends() {
  static gulong hook = 0;
  if (hook != 0) return;
  const GType view = g_type_from_name("WebKitWebView");
  const guint signal =
      view != 0 ? g_signal_lookup("web-process-terminated", view) : 0;
  if (signal == 0) return;
  hook = g_signal_add_emission_hook(
      signal, 0,
      [](GSignalInvocationHint*, guint n, const GValue* values,
         gpointer) -> gboolean {
        g_web_process_end = n > 1 && G_VALUE_HOLDS_ENUM(&values[1])
                                ? g_value_get_enum(&values[1])
                                : kWebProcessEndUnknown;
        return TRUE;  // stays
      },
      nullptr, nullptr);
}

// The reason of the end being told now (from inside `process_gone`).
inline int take_web_process_end() {
  const int reason = g_web_process_end;
  g_web_process_end = kWebProcessEndUnknown;
  return reason;
}

}  // namespace oc
