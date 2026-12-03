package dev.opencord.voiceservice

import android.Manifest
import android.app.Notification
import android.app.PendingIntent
import android.app.Service
import android.content.Intent
import android.content.pm.PackageManager
import android.content.pm.ServiceInfo
import android.media.AudioAttributes
import android.media.AudioFocusRequest
import android.media.AudioManager
import android.os.Build
import android.os.IBinder
import android.os.ResultReceiver
import android.util.Log
import androidx.core.app.NotificationChannelCompat
import androidx.core.app.NotificationCompat
import androidx.core.app.NotificationManagerCompat
import androidx.core.app.ServiceCompat
import androidx.core.content.ContextCompat

/**
 * Runs while this device is in a voice channel, so Android keeps the
 * process, the microphone and playback going with the app in the
 * background. The call itself lives in the Rust core; this only holds the
 * process in the foreground under an ongoing notification that opens the
 * app, and holds audio focus so other apps pause for the call.
 */
class VoiceService : Service() {
  private var focus: AudioFocusRequest? = null
  private var title = DEFAULT_TITLE
  private var text = ""

  // A screen share's consent was given: the mediaProjection type is held
  // (Android 14 allows it only after consent, and the projection only
  // after it is held). The video-view module asks by action, by name.
  private var projecting = false

  // In the foreground for a call (or a consent) already.
  private var running = false

  override fun onBind(intent: Intent?): IBinder? = null

  override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
    ensureChannel()
    when (intent?.action) {
      ACTION_PROJECTION_ON -> {
        projecting = true
        val held = foreground()
        // Without it, the service must still be in the foreground in time.
        if (!held) {
          projecting = false
          foreground()
        }
        answer(intent, held)
      }
      ACTION_PROJECTION_OFF -> {
        projecting = false
        // The call ended first: this ask alone would start the service
        // again (startService, so no foreground is owed).
        if (!running) {
          stopSelf()
          return START_NOT_STICKY
        }
        foreground()
      }
      else -> {
        title = intent?.getStringExtra(EXTRA_TITLE) ?: DEFAULT_TITLE
        text = intent?.getStringExtra(EXTRA_TEXT).orEmpty()
        foreground()
      }
    }
    holdAudioFocus()
    // A restarted service would hold a call the core no longer has.
    return START_NOT_STICKY
  }

  /** In the foreground with the types the call needs now; false when the system refused them. */
  private fun foreground(): Boolean =
    try {
      ServiceCompat.startForeground(this, NOTIFICATION_ID, notification(title, text), serviceTypes())
      running = true
      true
    } catch (error: RuntimeException) {
      // SecurityException or ForegroundServiceTypeException (Android 14).
      Log.w(TAG, "the foreground service types were refused: $error")
      false
    }

  @Suppress("DEPRECATION") // getParcelableExtra(String) before Android 13
  private fun answer(intent: Intent, held: Boolean) {
    val receiver =
      if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
        intent.getParcelableExtra(EXTRA_ANSWER, ResultReceiver::class.java)
      } else {
        intent.getParcelableExtra(EXTRA_ANSWER)
      }
    receiver?.send(if (held) 0 else 1, null)
  }

  // Swiping the app away ends the call with it, as leaving would.
  override fun onTaskRemoved(rootIntent: Intent?) {
    stopSelf()
  }

  override fun onDestroy() {
    focus?.let { getSystemService(AudioManager::class.java).abandonAudioFocusRequest(it) }
    focus = null
    super.onDestroy()
  }

  /**
   * The core plays and records through cpal's media streams, which take no
   * focus of their own, so other apps would play on over the call. As
   * LiveKit's Android client does for a call, focus is gained for the
   * call's length; in media mode, since the core's streams are media
   * streams (the volume keys move them).
   */
  private fun holdAudioFocus() {
    if (focus != null) return
    val attributes = AudioAttributes.Builder()
      .setUsage(AudioAttributes.USAGE_MEDIA)
      .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH)
      .build()
    val request = AudioFocusRequest.Builder(AudioManager.AUDIOFOCUS_GAIN)
      .setAudioAttributes(attributes)
      // The call goes on whoever takes focus: a phone call takes the
      // microphone itself, and the user leaves voice from the app.
      .setOnAudioFocusChangeListener { }
      .build()
    getSystemService(AudioManager::class.java).requestAudioFocus(request)
    focus = request
  }

  private fun serviceTypes(): Int {
    val microphone =
      ContextCompat.checkSelfPermission(this, Manifest.permission.RECORD_AUDIO) == PackageManager.PERMISSION_GRANTED
    return ServiceTypes.of(Build.VERSION.SDK_INT, microphone, projecting)
  }

  private fun ensureChannel() {
    val channel = NotificationChannelCompat.Builder(CHANNEL_ID, NotificationManagerCompat.IMPORTANCE_LOW)
      .setName(CHANNEL_NAME)
      .setShowBadge(false)
      .build()
    NotificationManagerCompat.from(this).createNotificationChannel(channel)
  }

  private fun notification(title: String, text: String): Notification {
    val builder = NotificationCompat.Builder(this, CHANNEL_ID)
      .setSmallIcon(R.drawable.opencord_voice_notification)
      .setContentTitle(title)
      .setOngoing(true)
      .setOnlyAlertOnce(true)
      .setSilent(true)
      .setCategory(NotificationCompat.CATEGORY_CALL)
      .setForegroundServiceBehavior(NotificationCompat.FOREGROUND_SERVICE_IMMEDIATE)
    if (text.isNotEmpty()) builder.setContentText(text)
    openApp()?.let { builder.setContentIntent(it) }
    return builder.build()
  }

  /** Brings the app's task back as it was, without starting it over. */
  private fun openApp(): PendingIntent? {
    val launch = packageManager.getLaunchIntentForPackage(packageName) ?: return null
    launch.flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_RESET_TASK_IF_NEEDED
    return PendingIntent.getActivity(
      this,
      0,
      launch,
      PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
    )
  }

  companion object {
    private const val TAG = "OpencordVoice"
    const val EXTRA_TITLE = "title"
    const val EXTRA_TEXT = "text"

    // The video-view module's ProjectionService sends these by name.
    const val ACTION_PROJECTION_ON = "dev.opencord.voiceservice.action.PROJECTION_ON"
    const val ACTION_PROJECTION_OFF = "dev.opencord.voiceservice.action.PROJECTION_OFF"
    const val EXTRA_ANSWER = "answer"
    private const val DEFAULT_TITLE = "In voice"
    private const val CHANNEL_ID = "voice"
    private const val CHANNEL_NAME = "Voice"
    private const val NOTIFICATION_ID = 7710
  }
}

/**
 * The foreground service's types. Android 14 refuses the microphone type
 * without RECORD_AUDIO granted, so it is claimed only then (playback alone
 * still keeps listening going), and the mediaProjection type only after the
 * person consented to a screen share (`projecting`): claimed before, the
 * system refuses the whole call.
 */
internal object ServiceTypes {
  fun of(sdk: Int, microphone: Boolean, projecting: Boolean): Int {
    if (sdk < Build.VERSION_CODES.Q) return 0
    var types = ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PLAYBACK
    if (microphone && sdk >= Build.VERSION_CODES.R) types = types or ServiceInfo.FOREGROUND_SERVICE_TYPE_MICROPHONE
    if (projecting) types = types or ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PROJECTION
    return types
  }
}
