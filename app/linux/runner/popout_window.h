#ifndef RUNNER_POPOUT_WINDOW_H_
#define RUNNER_POPOUT_WINDOW_H_

#include <flutter_linux/flutter_linux.h>
#include <gtk/gtk.h>

// Connects the "dev.opencord/popout_window" method channel: a member of a
// call in a window of its own, as many as the app asks for, each an
// ordinary window with the system's frame and a Flutter view on the engine
// of `main_view`. The app names each window by an id.
void popout_window_register(GtkWindow* main_window, FlView* main_view);

#endif  // RUNNER_POPOUT_WINDOW_H_
