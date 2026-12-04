package dev.opencord.videoview

import android.Manifest
import android.annotation.SuppressLint
import android.content.Context
import android.content.pm.PackageManager
import android.graphics.SurfaceTexture
import android.hardware.camera2.CameraCaptureSession
import android.hardware.camera2.CameraCharacteristics
import android.hardware.camera2.CameraDevice
import android.hardware.camera2.CameraManager
import android.hardware.camera2.CaptureRequest
import android.hardware.display.DisplayManager
import android.os.Handler
import android.os.HandlerThread
import android.os.Looper
import android.util.Log
import android.util.Range
import android.view.Display
import android.view.Surface
import java.nio.ByteBuffer
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit

/**
 * The phone's camera as a sender (phone P7, Task 9): Camera2 into one
 * SurfaceTexture, drawn on the GPU into each wanted layer's encoder and the
 * preview ([CameraGl]). The camera, the GL context and every encoder are
 * this sender's thread's; the core's callbacks post to it and return.
 *
 * Its track lives as long as the sender: flipping cameras, the display
 * turning and the background change what feeds the encoders, never the
 * sender. In the background the camera closes and the encoders stop (the
 * system takes both away); in front again they start, and new encoders
 * begin with a keyframe.
 */
internal class CameraSender(
  val id: Long,
  layers: List<LayerSpec>,
  private val context: Context,
  private val sink: Bridge.Sending,
  private val onEnded: (CameraSender) -> Unit = {},
) {
  private val thread = HandlerThread("opencord-camera-$id").apply { start() }
  private val handler = Handler(thread.looper)
  private val outputs = HandlerThread("opencord-encode-$id").apply { start() }
  private val manager = context.getSystemService(CameraManager::class.java)
  private val displays = context.getSystemService(DisplayManager::class.java)

  // The sender's thread's, all of it.
  private val plan = SenderLayers(layers)
  private val encoders = arrayOfNulls<LayerEncoder>(layers.size)
  private val targets = arrayOfNulls<CameraGl.Target>(layers.size)
  private var gl: CameraGl? = null
  private var cameraSurface: Surface? = null
  private var camera: CameraDevice? = null
  private var session: CameraCaptureSession? = null
  private var cameraId: String? = null
  private var front = false
  private var sensorOrientation = 90
  private var captureSize = 1280 to 720
  private var displayDegrees = 0
  private var portrait = false
  private var preview: CameraGl.Target? = null
  private var previewSurface: Surface? = null
  private var previewSize = 0 to 0
  private var active = VideoLifecycle.active
  private var ended = false

  // openCamera asked and its answer not come yet: the sender's thread must
  // live until it does, to close a device that opens after the end.
  private var opening = false
  private var threadsQuit = false

  /** Camera pictures drawn (for the tests). */
  @Volatile var frames = 0
    private set

  /** Pictures drawn into the preview (for the tests). */
  @Volatile var previewFrames = 0
    private set

  private val displayListener =
    object : DisplayManager.DisplayListener {
      override fun onDisplayAdded(displayId: Int) {}

      override fun onDisplayRemoved(displayId: Int) {}

      override fun onDisplayChanged(displayId: Int) {
        if (displayId == Display.DEFAULT_DISPLAY) turned()
      }
    }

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
        handler.post { fail("The camera's encoder failed.") }
      }
    }

  fun start() = handler.post {
    try {
      val gl = CameraGl(handler) { frame() }
      this.gl = gl
      cameraSurface = Surface(gl.surfaceTexture)
      displays.registerDisplayListener(displayListener, handler)
      displayDegrees = currentDisplayDegrees()
      cameraId = CameraChoice.first(cameras())?.id
      CameraPreviews.current?.let { attach(it.surface, it.width, it.height) }
      if (cameraId == null) return@post fail("There is no camera.")
      if (active) open()
    } catch (error: RuntimeException) {
      Log.w(TAG, "the camera could not start: $error")
      fail("The camera could not start.")
    }
  }

  // The core's.

  fun encode(mask: Int, bitrates: IntArray) = handler.post {
    if (ended) return@post
    for (change in plan.encode(mask, bitrates)) {
      when (change) {
        is SenderLayers.Change.Start -> if (camera != null) startEncoder(change.layer)
        is SenderLayers.Change.Stop -> stopEncoder(change.layer)
        is SenderLayers.Change.Bitrate -> encoders[change.layer]?.setBitrate(change.bitrate)
      }
    }
  }

  fun keyframe(layer: Int) = handler.post { encoders.getOrNull(layer)?.requestKeyframe() }

  /** Stops for good, without telling the core (it asked). */
  fun stop() = handler.post { end() }

  // The app's.

  /** Flips to the camera facing the other way; false when there is none. */
  fun flip(): Boolean {
    val next = CameraChoice.flipped(cameras(), runOn { cameraId }) ?: return false
    switchTo(next.id)
    return true
  }

  /** Feeds the same encoders from camera [id] (a flip; the tests reopen the one camera). */
  fun switchTo(id: String) = handler.post {
    if (ended) return@post
    closeCamera()
    cameraId = id
    if (active) open()
  }

  fun setActive(active: Boolean) = handler.post {
    if (ended || active == this.active) return@post
    this.active = active
    if (active) {
      open()
    } else {
      // The system takes the camera and the codecs away in the background:
      // let them go first. The track stays; nobody is told it ended.
      closeCamera()
      for (layer in encoders.indices) stopEncoder(layer)
    }
  }

  /** Draws the preview into [surface] too; replaces any other. */
  fun attach(surface: Surface, width: Int, height: Int) = handler.post {
    if (ended) return@post
    if (surface !== previewSurface) {
      preview?.release()
      preview = null
      previewSurface = surface
      preview = gl?.let { gl -> runCatching { gl.target(surface) }.getOrNull() }
    }
    previewSize = width to height
    transforms()
  }

  /** Stops drawing into [surface]; returns once nothing draws into it. */
  fun detach(surface: Surface) {
    val detached =
      runOnOrGiveUp {
        if (surface === previewSurface) {
          preview?.release()
          preview = null
          previewSurface = null
        }
      }
    // Never GL off the sender's thread: its context is current there only.
    if (!detached) Log.w(TAG, "the preview's surface went while the camera's thread was busy")
  }

  /** The layers' encoders now (for the tests). */
  fun encoders(): List<LayerEncoder?> = runOn { encoders.toList() }

  // The sender's thread.

  private fun cameras(): List<CameraChoice.Camera> =
    try {
      manager.cameraIdList.mapNotNull { id ->
        val facing = manager.getCameraCharacteristics(id).get(CameraCharacteristics.LENS_FACING)
        if (facing == CameraCharacteristics.LENS_FACING_EXTERNAL) null else CameraChoice.Camera(id, facing == CameraCharacteristics.LENS_FACING_FRONT)
      }
    } catch (error: Exception) {
      emptyList()
    }

  @SuppressLint("MissingPermission") // checked in CameraSenders.start
  private fun open() {
    val id = cameraId ?: return
    if (camera != null || ended) return
    val characteristics = manager.getCameraCharacteristics(id)
    front = characteristics.get(CameraCharacteristics.LENS_FACING) == CameraCharacteristics.LENS_FACING_FRONT
    sensorOrientation = characteristics.get(CameraCharacteristics.SENSOR_ORIENTATION) ?: 90
    val map = characteristics.get(CameraCharacteristics.SCALER_STREAM_CONFIGURATION_MAP)
    val sizes = map?.getOutputSizes(SurfaceTexture::class.java)?.map { it.width to it.height }.orEmpty()
    captureSize = Orientation.captureSize(sizes) ?: (1280 to 720)
    gl?.surfaceTexture?.setDefaultBufferSize(captureSize.first, captureSize.second)
    val fps = characteristics.get(CameraCharacteristics.CONTROL_AE_AVAILABLE_TARGET_FPS_RANGES)?.map { it.lower to it.upper }.orEmpty()
    val range = CameraChoice.fpsRange(fps)
    reshape()
    Log.i(TAG, "camera $id (front $front, sensor $sensorOrientation) at ${captureSize.first}x${captureSize.second}, fps $range")
    try {
      opening = true
      manager.openCamera(
        id,
        object : CameraDevice.StateCallback() {
          override fun onOpened(device: CameraDevice) {
            opening = false
            if (ended || !active || cameraId != id || camera != null) {
              device.close()
              if (ended) quitThreads()
              return
            }
            camera = device
            configure(device, range)
          }

          override fun onDisconnected(device: CameraDevice) {
            opening = false
            device.close()
            if (ended) return quitThreads()
            if (camera !== device) return
            camera = null
            session = null
            // Another app took it while we were in front; in the
            // background it is the system's, and we close it anyway.
            if (active) fail("Another app is using the camera.", reason = 0)
          }

          override fun onError(device: CameraDevice, error: Int) {
            opening = false
            device.close()
            if (ended) return quitThreads()
            if (camera !== device && camera != null) return
            camera = null
            session = null
            Log.w(TAG, "camera $id failed: $error")
            if (active) fail("The camera stopped working.")
          }
        },
        handler,
      )
    } catch (error: Exception) {
      opening = false
      Log.w(TAG, "camera $id could not open: $error")
      fail("The camera could not start.")
    }
  }

  @Suppress("DEPRECATION") // createCaptureSession(List): SessionConfiguration needs API 28
  private fun configure(device: CameraDevice, range: Pair<Int, Int>?) {
    val surface = cameraSurface ?: return
    for (layer in encoders.indices) if (plan.wanted(layer) && encoders[layer] == null) startEncoder(layer)
    try {
      device.createCaptureSession(
        listOf(surface),
        object : CameraCaptureSession.StateCallback() {
          override fun onConfigured(session: CameraCaptureSession) {
            if (camera !== device) {
              session.close()
              return
            }
            this@CameraSender.session = session
            try {
              val request =
                device.createCaptureRequest(CameraDevice.TEMPLATE_RECORD).apply {
                  addTarget(surface)
                  if (range != null) set(CaptureRequest.CONTROL_AE_TARGET_FPS_RANGE, Range(range.first, range.second))
                }
              session.setRepeatingRequest(request.build(), null, handler)
            } catch (error: Exception) {
              Log.w(TAG, "the camera's request failed: $error")
              if (active) fail("The camera could not start.")
            }
          }

          override fun onConfigureFailed(session: CameraCaptureSession) {
            if (camera === device && active) fail("The camera could not start.")
          }
        },
        handler,
      )
    } catch (error: Exception) {
      Log.w(TAG, "the camera's session failed: $error")
      fail("The camera could not start.")
    }
  }

  private fun closeCamera() {
    session = null
    camera?.close()
    camera = null
  }

  private fun currentDisplayDegrees(): Int = Orientation.degrees(displays.getDisplay(Display.DEFAULT_DISPLAY)?.rotation ?: Surface.ROTATION_0)

  // The display turned: the picture turns with it, and a change between
  // portrait and landscape makes new encoders of the other shape.
  private fun turned() {
    val degrees = currentDisplayDegrees()
    if (degrees == displayDegrees || ended) return
    displayDegrees = degrees
    reshape()
  }

  private fun reshape() {
    val portrait = Orientation.portrait(sensorOrientation, displayDegrees, captureSize.first, captureSize.second)
    if (portrait != this.portrait) {
      this.portrait = portrait
      for (layer in encoders.indices) {
        if (encoders[layer] != null) {
          stopEncoder(layer)
          startEncoder(layer)
        }
      }
    }
    transforms()
  }

  private fun transforms() {
    val (long, short) = maxOf(captureSize.first, captureSize.second) to minOf(captureSize.first, captureSize.second)
    val upright = if (portrait) short.toFloat() / long else long.toFloat() / short
    for (layer in encoders.indices) {
      val encoder = encoders[layer] ?: continue
      targets[layer]?.transform =
        Orientation.textureTransform(displayDegrees, upright, encoder.width.toFloat() / encoder.height, mirrorOutput = false, unmirrorFront = front)
    }
    val (width, height) = previewSize
    if (width > 0 && height > 0) {
      preview?.transform =
        Orientation.textureTransform(displayDegrees, upright, width.toFloat() / height, mirrorOutput = front, unmirrorFront = front)
    }
  }

  private fun startEncoder(layer: Int) {
    val gl = gl ?: return
    if (encoders[layer] != null || !active || ended) return
    val (width, height) = Orientation.encodedSize(plan.specs[layer], portrait)
    try {
      val encoder = LayerEncoder(layer, width, height, plan.specs[layer].fps, plan.bitrate(layer), Handler(outputs.looper), sending)
      encoders[layer] = encoder
      targets[layer] = gl.target(encoder.surface)
      transforms()
    } catch (error: Exception) {
      Log.w(TAG, "layer $layer's encoder could not start: $error")
      encoders[layer]?.stop()
      encoders[layer] = null
      fail("The camera's encoder could not start.")
    }
  }

  // GL's window surface goes before the encoder it draws into. Whether the
  // layer is wanted is the plan's: this only lets the codec go.
  private fun stopEncoder(layer: Int) {
    targets[layer]?.release()
    targets[layer] = null
    encoders[layer]?.stop()
    encoders[layer] = null
  }

  private fun frame() {
    val gl = gl ?: return
    val timestamp = gl.latch()
    if (timestamp < 0 || ended || camera == null) return
    frames++
    for (layer in encoders.indices) {
      val encoder = encoders[layer] ?: continue
      val target = targets[layer] ?: continue
      if (!encoder.pacer.due(timestamp)) continue
      gl.draw(target, encoder.width, encoder.height, timestamp)
    }
    val preview = preview ?: return
    val (width, height) = previewSize
    if (width > 0 && height > 0) {
      gl.draw(preview, width, height, null)
      previewFrames++
    }
  }

  /** The camera ended by itself: the core hears why, and the sender stops. */
  private fun fail(message: String, reason: Int = 1) {
    if (ended) return
    end()
    sink.senderStopped(id, reason, message)
  }

  private fun end() {
    if (ended) return
    ended = true
    displays.unregisterDisplayListener(displayListener)
    closeCamera()
    for (layer in encoders.indices) stopEncoder(layer)
    preview?.release()
    preview = null
    previewSurface = null
    cameraSurface?.release()
    cameraSurface = null
    gl?.release()
    gl = null
    onEnded(this)
    if (opening) {
      // A camera still opening is closed when it answers (onOpened); if it
      // never does, the threads go anyway.
      handler.postDelayed({ quitThreads() }, OPEN_WAIT_MS)
    } else {
      quitThreads()
    }
  }

  private fun quitThreads() {
    if (threadsQuit) return
    threadsQuit = true
    outputs.quitSafely()
    thread.quitSafely()
  }

  /**
   * Runs [block] on the sender's thread and waits for it; false (without
   * running it here) when the thread is gone or busy past the wait. A gone
   * thread means the sender ended, and its end let every surface go.
   */
  private fun runOnOrGiveUp(block: () -> Unit): Boolean {
    if (Looper.myLooper() == thread.looper) {
      block()
      return true
    }
    val done = CountDownLatch(1)
    val posted =
      handler.post {
        block()
        done.countDown()
      }
    return posted && done.await(DETACH_WAIT_MS, TimeUnit.MILLISECONDS)
  }

  /** Holds the sender's thread until [release] counts down (for the tests). */
  internal fun holdThread(release: CountDownLatch) {
    handler.post { release.await(10, TimeUnit.SECONDS) }
  }

  /** Whether a preview surface is drawn into now (for the tests). */
  fun previewAttached(): Boolean = runOn { preview != null }

  private fun <T> runOn(block: () -> T): T {
    if (Looper.myLooper() == thread.looper) return block()
    val done = CountDownLatch(1)
    var result: Result<T>? = null
    val posted =
      handler.post {
        result = runCatching(block)
        done.countDown()
      }
    // The thread has quit (the sender ended): nothing else runs there.
    if (!posted || !done.await(2, TimeUnit.SECONDS)) return block()
    return result!!.getOrThrow()
  }

  private companion object {
    const val TAG = "OpencordCamera"
    const val OPEN_WAIT_MS = 3_000L
    const val DETACH_WAIT_MS = 2_000L
  }
}

/** The preview's surface, for the sender that starts after the preview mounted. */
internal object CameraPreviews {
  class Preview(val surface: Surface, val width: Int, val height: Int)

  @Volatile var current: Preview? = null
}

/**
 * The camera senders the core started, by id: one at a time (a phone has
 * one camera stream). Started from the core's thread through the shim.
 */
internal object CameraSenders : Bridge.Senders {
  /** The application's, set when the module starts. */
  @Volatile var context: Context? = null

  private val senders = ConcurrentHashMap<Long, CameraSender>()

  init {
    VideoLifecycle.addListener { active -> senders.values.forEach { it.setActive(active) } }
  }

  /** opencord_video.h's support bits for sending: the camera when the phone has one. */
  fun support(context: Context): Int =
    if (context.packageManager.hasSystemFeature(PackageManager.FEATURE_CAMERA_ANY)) 2 else 0

  override fun startSender(senderId: Long, kind: Int, layers: List<LayerSpec>): Int {
    if (kind != 0) return -1 // the screen: Task 12
    val context = context ?: return -1
    if (layers.isEmpty()) return -1
    if (context.checkSelfPermission(Manifest.permission.CAMERA) != PackageManager.PERMISSION_GRANTED) {
      Log.w("OpencordCamera", "no camera permission: the camera can't start")
      return -2
    }
    // The core stops a camera before it starts another; this is in case.
    for (other in senders.values) other.stop()
    senders.clear()
    val sender = CameraSender(senderId, layers, context, Bridge.sending, onEnded = { senders.remove(it.id, it) })
    senders[senderId] = sender
    sender.start()
    return 0
  }

  override fun encode(senderId: Long, mask: Int, bitrates: IntArray, fpsScale: Float, sizeScale: Float) {
    senders[senderId]?.encode(mask, bitrates)
  }

  override fun keyframe(senderId: Long, layer: Int) {
    senders[senderId]?.keyframe(layer)
  }

  override fun stopSender(senderId: Long) {
    senders.remove(senderId)?.stop()
  }

  /** The camera that runs now flips; nothing when none runs. */
  fun flip() {
    senders.values.firstOrNull()?.flip()
  }

  fun attachPreview(surface: Surface, width: Int, height: Int) {
    CameraPreviews.current = CameraPreviews.Preview(surface, width, height)
    senders.values.forEach { it.attach(surface, width, height) }
  }

  fun detachPreview(surface: Surface) {
    if (CameraPreviews.current?.surface === surface) CameraPreviews.current = null
    senders.values.forEach { it.detach(surface) }
  }
}
