package dev.opencord.videoview

import android.app.Activity
import android.content.Context
import android.content.Intent
import android.media.projection.MediaProjectionManager
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.os.ResultReceiver
import android.util.Log

/**
 * The person's consent to share the screen, and the voice service's
 * mediaProjection type that Android 14 wants around it (phone P7, Task 12):
 *
 * 1. `prepareScreenShare()` shows the system's dialog;
 * 2. on yes, the voice service (the voice-service module's, by name) runs
 *    in the foreground with the mediaProjection type, and says so;
 * 3. the app gets the screen's size and asks the core to go live, which
 *    starts a screen sender; it takes the consent ([take]) and makes the
 *    projection from it;
 * 4. when the share ends, the service drops the type again ([ended]).
 *
 * Main thread, but for [take] (the core's thread): every entry holds the
 * object's lock.
 */
internal object ScreenShare : ScreenSenders.Projections {
  private const val TAG = "OpencordScreen"
  private const val REQUEST = 0x5C5E

  // ScreenSender's density follows the screen's width, as prepared.
  @Volatile var screenSize: Pair<Int, Int>? = null
    private set

  private var flow: ScreenConsentFlow? = null
  private var context: Context? = null

  /**
   * Asks the person; [done] gets the screen's width and height in pixels
   * once the share may start, or null (refused, or the service couldn't
   * take the type). Only one at a time: a second ask while one is up gets
   * null.
   */
  @Synchronized
  fun prepare(activity: Activity, done: (Pair<Int, Int>?) -> Unit) {
    val context = activity.applicationContext
    this.context = context
    val manager = activity.getSystemService(MediaProjectionManager::class.java)
    if (manager == null) {
      done(null)
      return
    }
    val size = screenSize(activity)
    lateinit var created: ScreenConsentFlow
    created =
      ScreenConsentFlow(
        askPerson = { activity.startActivityForResult(manager.createScreenCaptureIntent(), REQUEST) },
        startServiceType = { ProjectionService.start(context) { ok -> synchronized(this) { created.serviceAnswered(ok) } } },
        stopServiceType = { ProjectionService.stop(context) },
        finish = { ready ->
          if (ready != null) screenSize = size
          done(if (ready != null) size else null)
        },
      )
    val previous = flow
    if (previous != null && previous.state != ScreenConsentFlow.State.IDLE && previous.state != ScreenConsentFlow.State.READY) {
      done(null)
      return
    }
    previous?.cancel()
    flow = created
    try {
      created.begin()
    } catch (error: RuntimeException) {
      Log.w(TAG, "the system's dialog did not open: $error")
      created.answered(0, null)
    }
  }

  /** The dialog's answer, from the module's OnActivityResult. */
  @Synchronized
  fun answered(requestCode: Int, resultCode: Int, data: Intent?) {
    if (requestCode != REQUEST) return
    flow?.answered(resultCode, data)
  }

  /** The consent goes unused (the core refused, the app gave up): the service drops the type. */
  @Synchronized
  fun cancel() {
    flow?.cancel()
  }

  @Synchronized
  override fun take(context: Context): ScreenSource? {
    val ready = flow?.take() ?: return null
    val manager = context.getSystemService(MediaProjectionManager::class.java) ?: return null
    return try {
      val projection = manager.getMediaProjection(ready.resultCode, ready.data as Intent)
      if (projection == null) {
        ProjectionService.stop(context)
        null
      } else {
        ProjectionSource(projection)
      }
    } catch (error: RuntimeException) {
      Log.w(TAG, "the projection could not be made: $error")
      ProjectionService.stop(context)
      null
    }
  }

  override fun ended(context: Context) {
    ProjectionService.stop(context)
  }

  /** The screen's size in pixels as the person holds it now. */
  @Suppress("DEPRECATION") // getRealMetrics before Android 11
  private fun screenSize(activity: Activity): Pair<Int, Int> {
    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
      val bounds = activity.windowManager.currentWindowMetrics.bounds
      return bounds.width() to bounds.height()
    }
    val metrics = android.util.DisplayMetrics()
    activity.windowManager.defaultDisplay.getRealMetrics(metrics)
    return metrics.widthPixels to metrics.heightPixels
  }
}

/**
 * The voice service's mediaProjection type, asked for by name: the
 * voice-service module's VoiceService (its manifest declares the type), so
 * neither module builds against the other.
 */
internal object ProjectionService {
  private const val TAG = "OpencordScreen"
  const val SERVICE = "dev.opencord.voiceservice.VoiceService"
  const val ACTION_ON = "dev.opencord.voiceservice.action.PROJECTION_ON"
  const val ACTION_OFF = "dev.opencord.voiceservice.action.PROJECTION_OFF"
  const val EXTRA_ANSWER = "answer"

  /** How long the service has to say it runs with the type. */
  private const val WAIT_MS = 5_000L

  /** [answered] (main thread) says whether the service runs with the type now. */
  fun start(context: Context, answered: (Boolean) -> Unit) {
    val main = Handler(Looper.getMainLooper())
    var once = false
    val answer = { ok: Boolean ->
      if (!once) {
        once = true
        answered(ok)
      }
    }
    val receiver =
      object : ResultReceiver(main) {
        override fun onReceiveResult(resultCode: Int, resultData: Bundle?) {
          answer(resultCode == 0)
        }
      }
    val intent = Intent(ACTION_ON).setClassName(context, SERVICE).putExtra(EXTRA_ANSWER, receiver)
    try {
      context.startForegroundService(intent)
    } catch (error: RuntimeException) {
      Log.w(TAG, "the voice service could not take the projection type: $error")
      main.post { answer(false) }
      return
    }
    main.postDelayed({ answer(false) }, WAIT_MS)
  }

  fun stop(context: Context) {
    try {
      context.startService(Intent(ACTION_OFF).setClassName(context, SERVICE))
    } catch (error: RuntimeException) {
      // Not running (the call ended first): nothing holds the type.
      Log.i(TAG, "the voice service is not there to drop the projection type: $error")
    }
  }
}
