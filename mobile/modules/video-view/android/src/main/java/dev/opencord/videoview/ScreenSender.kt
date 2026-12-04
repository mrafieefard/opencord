package dev.opencord.videoview

import android.Manifest
import android.annotation.SuppressLint
import android.content.Context
import android.content.pm.PackageManager
import android.hardware.display.DisplayManager
import android.hardware.display.VirtualDisplay
import android.media.AudioFormat
import android.media.AudioPlaybackCaptureConfiguration
import android.media.AudioRecord
import android.media.projection.MediaProjection
import android.os.Build
import android.os.Handler
import android.os.HandlerThread
import android.os.Looper
import android.os.Process
import android.util.Log
import android.view.Surface
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.util.concurrent.ConcurrentHashMap

/** What a screen sender captures: the system's projection, or a test's fake. */
internal interface ScreenSource {
  /**
   * Starts drawing the screen into [surface], [width]×[height] at
   * [densityDpi]. [stopped] is called, on any thread, when the system ends
   * the capture (Android's Stop, another app taking the projection).
   */
  fun start(surface: Surface, width: Int, height: Int, densityDpi: Int, stopped: () -> Unit)

  /** What the phone plays, as configured for the screen's sound; null when it can't be had. */
  fun sound(): AudioRecord?

  /** Stops the capture; [start]'s `stopped` isn't called for it. */
  fun stop()
}

/**
 * The system's projection as a [ScreenSource]: one VirtualDisplay (Android
 * 14 lets a projection make only one), and the playback capture beside it.
 */
internal class ProjectionSource(private val projection: MediaProjection) : ScreenSource {
  private val main = Handler(Looper.getMainLooper())
  private var display: VirtualDisplay? = null
  private var callback: MediaProjection.Callback? = null

  @Volatile private var stopping = false

  override fun start(surface: Surface, width: Int, height: Int, densityDpi: Int, stopped: () -> Unit) {
    val callback =
      object : MediaProjection.Callback() {
        override fun onStop() {
          if (!stopping) stopped()
        }
      }
    this.callback = callback
    // Android 14 refuses a capture whose callback wasn't registered first.
    projection.registerCallback(callback, main)
    display =
      projection.createVirtualDisplay(
        "opencord-screen",
        width,
        height,
        densityDpi,
        DisplayManager.VIRTUAL_DISPLAY_FLAG_AUTO_MIRROR,
        surface,
        null,
        main,
      ) ?: throw IllegalStateException("no virtual display")
  }

  @SuppressLint("MissingPermission") // RECORD_AUDIO is checked before a share with sound starts
  override fun sound(): AudioRecord? {
    if (Build.VERSION.SDK_INT < ScreenSound.FIRST_SDK) return null
    return try {
      val config =
        AudioPlaybackCaptureConfiguration.Builder(projection)
          .apply { ScreenSound.USAGES.forEach { addMatchingUsage(it) } }
          // Opencord plays the call as media: never send it back out.
          .excludeUid(Process.myUid())
          .build()
      val format =
        AudioFormat.Builder()
          .setEncoding(AudioFormat.ENCODING_PCM_FLOAT)
          .setSampleRate(ScreenSound.SAMPLE_RATE)
          .setChannelMask(AudioFormat.CHANNEL_IN_STEREO)
          .build()
      val minimum = AudioRecord.getMinBufferSize(ScreenSound.SAMPLE_RATE, AudioFormat.CHANNEL_IN_STEREO, AudioFormat.ENCODING_PCM_FLOAT)
      val record =
        AudioRecord.Builder()
          .setAudioFormat(format)
          .setBufferSizeInBytes(maxOf(minimum, ScreenSound.BLOCK_BYTES * 8))
          .setAudioPlaybackCaptureConfig(config)
          .build()
      if (record.state == AudioRecord.STATE_INITIALIZED) {
        record
      } else {
        record.release()
        null
      }
    } catch (error: Exception) {
      Log.w(TAG, "the screen's sound can't be captured: $error")
      null
    }
  }

  override fun stop() {
    stopping = true
    display?.release()
    display = null
    callback?.let { projection.unregisterCallback(it) }
    callback = null
    projection.stop()
  }

  private companion object {
    const val TAG = "OpencordScreen"
  }
}

/**
 * The phone's screen as a sender (phone P7, Task 12): the projection draws
 * into one SurfaceTexture at the main layer's size, and the GPU draws that
 * into each wanted layer's encoder ([CameraGl]'s fan-out: Android 14 gives a
 * projection one VirtualDisplay). The GL context and every encoder are this
 * sender's thread's; the core's callbacks post to it and return.
 *
 * Unlike the camera, a share keeps going in the background: nothing here
 * listens to [VideoLifecycle]. A screen that doesn't change gives no new
 * pictures, so a keyframe request or a new encoder draws the last one again.
 */
internal class ScreenSender(
  val id: Long,
  layers: List<LayerSpec>,
  private val source: ScreenSource,
  private val sink: Bridge.Sending,
  private val withSound: Boolean = false,
  private val screenDpi: Int = 320,
  private val screenWidth: Int = 0,
  private val onEnded: (ScreenSender) -> Unit = {},
) {
  private val thread = HandlerThread("opencord-screen-$id").apply { start() }
  private val handler = Handler(thread.looper)
  private val outputs = HandlerThread("opencord-screen-encode-$id").apply { start() }

  // The sender's thread's, all of it.
  private val specs = layers
  private val plan = SenderLayers(layers)
  private val encoders = arrayOfNulls<LayerEncoder>(layers.size)
  private val targets = arrayOfNulls<CameraGl.Target>(layers.size)
  private val pacers = arrayOfNulls<FramePacer>(layers.size)
  private val presented = LongArray(layers.size)
  private var fpsScale = 1f
  private var sizeScale = 1f
  private var gl: CameraGl? = null
  private var screenSurface: Surface? = null
  private var latched = false
  private var sound: SoundThread? = null
  private var ended = false

  /** Screen pictures taken (for the tests). */
  @Volatile var frames = 0
    private set

  /** Pictures drawn again for a keyframe or a new encoder (for the tests). */
  @Volatile var redraws = 0
    private set

  /**
   * Ended because a new share replaced it: the voice service's projection
   * type is the new share's then, so this one's end must not drop it.
   */
  @Volatile var replaced = false

  /** Whether the sound is being captured (for the tests). */
  @Volatile var sounding = false
    private set

  private val sending =
    object : LayerEncoder.Sink {
      override fun encoded(
        layer: Int,
        keyframe: Boolean,
        width: Int,
        height: Int,
        capturedNs: Long,
        config: ByteArray?,
        buffer: ByteBuffer,
        offset: Int,
        size: Int,
      ) = sink.pushEncoded(id, layer, keyframe, width, height, capturedNs, config, buffer, offset, size)

      override fun failed(layer: Int) {
        handler.post { fail("The screen's encoder failed.") }
      }
    }

  fun start() = handler.post {
    try {
      val (width, height) = ScreenLayers.capture(specs) ?: return@post fail("The screen has no size.")
      val gl = CameraGl(handler) { frame() }
      this.gl = gl
      gl.surfaceTexture.setDefaultBufferSize(width, height)
      val surface = Surface(gl.surfaceTexture)
      screenSurface = surface
      for (layer in encoders.indices) if (plan.wanted(layer)) startEncoder(layer)
      if (ended) return@post
      source.start(surface, width, height, ScreenLayers.densityDpi(screenDpi, screenWidth, width)) {
        handler.post { fail("Screen sharing was stopped.", reason = 0) }
      }
      Log.i(TAG, "sharing the screen at ${width}x$height in ${specs.size} layer(s), sound $withSound")
      if (withSound) startSound()
    } catch (error: Exception) {
      Log.w(TAG, "the screen could not be shared: $error")
      fail("The screen could not be shared.")
    }
  }

  // The core's.

  fun encode(mask: Int, bitrates: IntArray, fpsScale: Float, sizeScale: Float) = handler.post {
    if (ended) return@post
    for (change in plan.encode(mask, bitrates)) {
      when (change) {
        is SenderLayers.Change.Start -> startEncoder(change.layer)
        is SenderLayers.Change.Stop -> stopEncoder(change.layer)
        is SenderLayers.Change.Bitrate -> encoders[change.layer]?.setBitrate(change.bitrate)
      }
    }
    val main = specs.size - 1
    if (main < 0) return@post
    if (fpsScale != this.fpsScale) {
      this.fpsScale = fpsScale
      if (encoders[main] != null) pacers[main] = FramePacer(ScreenLayers.fps(specs[main], true, fpsScale))
    }
    if (sizeScale != this.sizeScale) {
      val before = ScreenLayers.size(specs[main], true, this.sizeScale)
      this.sizeScale = sizeScale
      // A new size is a new encoder, from a keyframe.
      if (encoders[main] != null && ScreenLayers.size(specs[main], true, sizeScale) != before) {
        stopEncoder(main)
        startEncoder(main)
      }
    }
  }

  fun keyframe(layer: Int) = handler.post {
    val encoder = encoders.getOrNull(layer) ?: return@post
    encoder.requestKeyframe()
    // A still screen gives no next picture to make it on.
    redraw(layer)
  }

  /** Stops for good, without telling the core (it asked). */
  fun stop() = handler.post { end() }

  /** The layers' encoders now (for the tests). */
  fun encoders(): List<LayerEncoder?> {
    if (Looper.myLooper() == thread.looper) return encoders.toList()
    val result = java.util.concurrent.LinkedBlockingQueue<List<LayerEncoder?>>()
    if (!handler.post { result.put(encoders.toList()) }) return encoders.toList()
    return result.poll(2, java.util.concurrent.TimeUnit.SECONDS) ?: encoders.toList()
  }

  // The sender's thread.

  private fun startEncoder(layer: Int) {
    val gl = gl ?: return
    if (encoders[layer] != null || ended) return
    val main = ScreenLayers.isMain(layer, specs.size)
    val (width, height) = ScreenLayers.size(specs[layer], main, if (main) sizeScale else 1f)
    try {
      val encoder = LayerEncoder(layer, width, height, specs[layer].fps, plan.bitrate(layer), Handler(outputs.looper), sending)
      encoders[layer] = encoder
      targets[layer] = gl.target(encoder.surface)
      pacers[layer] = FramePacer(ScreenLayers.fps(specs[layer], main, if (main) fpsScale else 1f))
      // A still screen sends nothing new: the encoder starts from the last picture.
      redraw(layer)
    } catch (error: Exception) {
      Log.w(TAG, "layer $layer's encoder could not start: $error")
      encoders[layer]?.stop()
      encoders[layer] = null
      fail("The screen's encoder could not start.")
    }
  }

  // GL's window surface goes before the encoder it draws into.
  private fun stopEncoder(layer: Int) {
    targets[layer]?.release()
    targets[layer] = null
    encoders[layer]?.stop()
    encoders[layer] = null
    pacers[layer] = null
  }

  private fun frame() {
    val gl = gl ?: return
    if (gl.latch() < 0 || ended) return
    latched = true
    frames++
    val now = System.nanoTime()
    for (layer in encoders.indices) {
      val pacer = pacers[layer] ?: continue
      if (!pacer.due(now)) continue
      draw(layer, now)
    }
  }

  private fun redraw(layer: Int) {
    if (!latched || ended) return
    if (draw(layer, System.nanoTime())) redraws++
  }

  // Every layer's pictures go out in time order, a redraw's too.
  private fun draw(layer: Int, at: Long): Boolean {
    val gl = gl ?: return false
    val encoder = encoders[layer] ?: return false
    val target = targets[layer] ?: return false
    val time = maxOf(at, presented[layer] + 1_000)
    gl.draw(target, encoder.width, encoder.height, time)
    presented[layer] = time
    return true
  }

  private fun startSound() {
    val record = source.sound()
    if (record == null) {
      Log.w(TAG, "sharing the screen without its sound: it can't be captured")
      return
    }
    sound = SoundThread(record).also { it.start() }
  }

  /** The share ended by itself: the core hears why, and the sender stops. */
  private fun fail(message: String, reason: Int = 1) {
    if (ended) return
    end()
    sink.senderStopped(id, reason, message)
  }

  private fun end() {
    if (ended) return
    ended = true
    sound?.finish()
    sound = null
    // The projection first: nothing draws into the encoders after it.
    try {
      source.stop()
    } catch (error: RuntimeException) {
      Log.w(TAG, "the projection did not stop cleanly: $error")
    }
    for (layer in encoders.indices) stopEncoder(layer)
    screenSurface?.release()
    screenSurface = null
    gl?.release()
    gl = null
    onEnded(this)
    outputs.quitSafely()
    thread.quitSafely()
  }

  /** Reads the screen's sound in 10 ms blocks and hands each to the core. */
  private inner class SoundThread(private val record: AudioRecord) : Thread("opencord-screen-sound-$id") {
    @Volatile private var running = true

    override fun run() {
      val buffer = ByteBuffer.allocateDirect(ScreenSound.BLOCK_BYTES).order(ByteOrder.nativeOrder())
      try {
        record.startRecording()
      } catch (error: IllegalStateException) {
        Log.w(TAG, "the screen's sound did not start: $error")
        return
      }
      sounding = true
      while (running) {
        buffer.clear()
        val read = record.read(buffer, ScreenSound.BLOCK_BYTES, AudioRecord.READ_BLOCKING)
        if (read < 0) {
          Log.w(TAG, "the screen's sound stopped: $read")
          break
        }
        val frames = read / (ScreenSound.CHANNELS * 4)
        if (frames > 0 && running) sink.pushScreenAudio(id, buffer, frames)
      }
      sounding = false
    }

    fun finish() {
      running = false
      try {
        record.stop()
      } catch (error: IllegalStateException) {
        // Never started.
      }
      join(1_000)
      record.release()
    }
  }

  private companion object {
    const val TAG = "OpencordScreen"
  }
}

/**
 * The screen senders the core started, by id: one at a time. Each takes
 * the consent the app got just before (`prepareScreenShare`); without one,
 * none starts.
 */
internal object ScreenSenders {
  /** Where the projections come from: the person's consent, or a test's fake. */
  interface Projections {
    /** The consented projection, once; null without consent. */
    fun take(context: Context): ScreenSource?

    /** The share is over: the voice service lets go of its projection type. */
    fun ended(context: Context)
  }

  @Volatile var context: Context? = null

  @Volatile var projections: Projections = ScreenShare

  private val senders = ConcurrentHashMap<Long, ScreenSender>()

  /** opencord_video.h's support bits for the screen: the screen, and its sound from Android 10. */
  fun support(sdk: Int = Build.VERSION.SDK_INT): Int = 4 or (if (ScreenSound.offered(sdk)) 8 else 0)

  fun startSender(senderId: Long, kind: Int, layers: List<LayerSpec>): Int {
    val context = context ?: return -1
    if (layers.isEmpty()) return -1
    val source = projections.take(context)
    if (source == null) {
      Log.w("OpencordScreen", "no consent to share the screen: it can't start")
      return -2
    }
    for (other in senders.values) {
      other.replaced = true
      other.stop()
    }
    senders.clear()
    val withSound =
      ScreenSound.captures(
        asked = kind == 2,
        sdk = Build.VERSION.SDK_INT,
        recordAudioGranted = context.checkSelfPermission(Manifest.permission.RECORD_AUDIO) == PackageManager.PERMISSION_GRANTED,
      )
    val metrics = context.resources.displayMetrics
    val sender =
      ScreenSender(
        senderId,
        layers,
        source,
        Bridge.sending,
        withSound = withSound,
        screenDpi = metrics.densityDpi,
        screenWidth = ScreenShare.screenSize?.first ?: metrics.widthPixels,
        onEnded = {
          senders.remove(it.id, it)
          if (!it.replaced) projections.ended(context)
        },
      )
    senders[senderId] = sender
    sender.start()
    return 0
  }

  fun owns(senderId: Long): Boolean = senders.containsKey(senderId)

  fun encode(senderId: Long, mask: Int, bitrates: IntArray, fpsScale: Float, sizeScale: Float) {
    senders[senderId]?.encode(mask, bitrates, fpsScale, sizeScale)
  }

  fun keyframe(senderId: Long, layer: Int) {
    senders[senderId]?.keyframe(layer)
  }

  fun stopSender(senderId: Long) {
    senders.remove(senderId)?.stop()
  }
}

/**
 * The core's sender callbacks, to the camera's or the screen's senders by
 * kind (opencord_video.h: 0 the camera, 1 the screen, 2 the screen and its
 * sound) and then by id.
 */
internal object SenderRouter : Bridge.Senders {
  override fun startSender(senderId: Long, kind: Int, layers: List<LayerSpec>): Int =
    when (kind) {
      0 -> CameraSenders.startSender(senderId, kind, layers)
      1, 2 -> ScreenSenders.startSender(senderId, kind, layers)
      else -> -1
    }

  override fun encode(senderId: Long, mask: Int, bitrates: IntArray, fpsScale: Float, sizeScale: Float) {
    if (ScreenSenders.owns(senderId)) {
      ScreenSenders.encode(senderId, mask, bitrates, fpsScale, sizeScale)
    } else {
      CameraSenders.encode(senderId, mask, bitrates, fpsScale, sizeScale)
    }
  }

  override fun keyframe(senderId: Long, layer: Int) {
    if (ScreenSenders.owns(senderId)) ScreenSenders.keyframe(senderId, layer) else CameraSenders.keyframe(senderId, layer)
  }

  override fun stopSender(senderId: Long) {
    ScreenSenders.stopSender(senderId)
    CameraSenders.stopSender(senderId)
  }
}
