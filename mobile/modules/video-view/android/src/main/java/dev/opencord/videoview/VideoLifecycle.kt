package dev.opencord.videoview

import android.os.Handler
import android.os.Looper
import java.util.concurrent.CopyOnWriteArrayList

/**
 * Whether the app is in front, for everything that decodes or captures
 * video (phone P7, Task 8). In the background, Android takes hardware
 * codecs and the camera away, so every decoder stops (the tiles' budget
 * listens) and so does the camera sender (Task 9 adds its listener); the
 * track itself stays, and a screen share keeps going.
 *
 * Told by the module's own activity events (paused, resumed) and by
 * JavaScript's AppState (`setActive`), whichever comes first; telling it
 * the same twice does nothing.
 */
object VideoLifecycle {
  /** Called on the main thread when the app goes to the background or comes back. */
  fun interface Listener {
    fun activeChanged(active: Boolean)
  }

  private val listeners = CopyOnWriteArrayList<Listener>()
  private val main = Handler(Looper.getMainLooper())

  /** False while the app is in the background. */
  @Volatile var active = true
    private set

  fun addListener(listener: Listener) {
    listeners += listener
  }

  fun removeListener(listener: Listener) {
    listeners -= listener
  }

  /** From any thread: the change reaches the listeners on the main thread. */
  fun post(active: Boolean) {
    if (Looper.myLooper() == Looper.getMainLooper()) set(active) else main.post { set(active) }
  }

  /** Main thread only. */
  fun set(active: Boolean) {
    if (active == this.active) return
    this.active = active
    for (listener in listeners) listener.activeChanged(active)
  }
}
