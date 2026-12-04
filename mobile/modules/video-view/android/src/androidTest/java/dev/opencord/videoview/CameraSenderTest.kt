package dev.opencord.videoview

import android.Manifest
import android.content.pm.PackageManager
import android.graphics.SurfaceTexture
import android.hardware.camera2.CameraManager
import android.os.Handler
import android.os.Looper
import android.test.InstrumentationTestCase
import android.view.Surface
import java.nio.ByteBuffer
import java.util.Collections
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.CountDownLatch

// The camera sender on the emulator's own camera (Pixel_7 AVD: one back
// camera, software encoders): function, not speed. Needs the CAMERA
// permission granted to the test APK (androidTest/AndroidManifest.xml).
class CameraSenderTest : InstrumentationTestCase() {
  class Picture(val layer: Int, val keyframe: Boolean, val width: Int, val height: Int, val capturedNs: Long, val bytes: ByteArray)

  private class Recorder : Bridge.Sending {
    val pictures: MutableList<Picture> = Collections.synchronizedList(ArrayList())
    val stopped: MutableList<String> = Collections.synchronizedList(ArrayList())

    override fun pushEncoded(
      senderId: Long,
      layer: Int,
      keyframe: Boolean,
      width: Int,
      height: Int,
      capturedNs: Long,
      config: ByteArray?,
      buffer: ByteBuffer,
      offset: Int,
      size: Int,
    ) {
      val picture = ByteArray(size).also { buffer.duplicate().apply { position(offset) }.get(it) }
      pictures += Picture(layer, keyframe, width, height, capturedNs, (config ?: ByteArray(0)) + picture)
    }

    override fun senderStopped(senderId: Long, reason: Int, message: String) {
      stopped += "$senderId $reason $message"
    }

    fun of(layer: Int): List<Picture> = synchronized(pictures) { pictures.filter { it.layer == layer } }
  }

  private companion object {
    // Pictures a codec may hold or have finished when a keyframe is asked for.
    const val PIPELINE = 3
  }

  // phone_camera_layers(640, 360): l then m.
  private val layers = listOf(LayerSpec(320, 180, 15, 150_000), LayerSpec(640, 360, 30, 500_000))
  private val recorder = Recorder()
  private var sender: CameraSender? = null

  override fun setUp() {
    val context = instrumentation.targetContext
    assertEquals(
      "grant the camera: adb shell pm grant dev.opencord.videoview.test android.permission.CAMERA",
      PackageManager.PERMISSION_GRANTED,
      context.checkSelfPermission(Manifest.permission.CAMERA),
    )
  }

  override fun tearDown() {
    sender?.stop()
    Thread.sleep(300)
  }

  private fun started(): CameraSender {
    val sender = CameraSender(7, layers, instrumentation.targetContext, recorder)
    this.sender = sender
    sender.start()
    // The wait first: the message shows the state after it.
    val sending = Streams.waitFor(15_000) { recorder.of(0).size >= 3 && recorder.of(1).size >= 3 }
    assertTrue("both layers send pictures (frames ${sender.frames}, stopped ${recorder.stopped})", sending)
    return sender
  }

  // Fails if a layer the camera started with isn't encoded at its size with
  // SPS and PPS before its first keyframe, or the layers of one picture
  // don't share its capture time.
  fun test_both_layers_start_with_a_keyframe_and_its_parameter_sets() {
    started()
    for (layer in 0..1) {
      val first = recorder.of(layer).first()
      assertTrue("layer $layer starts with a keyframe", first.keyframe)
      assertEquals("an SPS first", 7, ParameterSets.firstNalType({ first.bytes[it] }, 0, first.bytes.size))
    }
    val (width, height) = recorder.of(1).first().let { it.width to it.height }
    assertEquals("m is 640x360 in one orientation or the other", setOf(360, 640), setOf(width, height))
    val small = recorder.of(0).map { it.capturedNs }.toSet()
    assertTrue("an l picture is an m picture's too", recorder.of(1).any { it.capturedNs in small })
    assertTrue(recorder.stopped.isEmpty())
  }

  // Review focus 4, Task 9's `an unwanted layer's encoder stops`. Fails if
  // the layer that left the mask keeps its encoder or sends any picture
  // after it was stopped, or the wanted one stops with it.
  fun test_an_unwanted_layers_encoder_stops() {
    val sender = started()
    val small = sender.encoders()[0]!!
    sender.encode(0b10, intArrayOf(0, 400_000))
    assertTrue("l's encoder released", Streams.waitFor(1000) { small.released })
    assertNull(sender.encoders()[0])
    val smallCount = recorder.of(0).size
    val mainCount = recorder.of(1).size
    Thread.sleep(1000)
    assertEquals("nothing more from l", smallCount, recorder.of(0).size)
    assertTrue("m goes on", recorder.of(1).size > mainCount + 3)

    // Wanted again: a new encoder, starting with a keyframe.
    sender.encode(0b11, intArrayOf(150_000, 400_000))
    assertTrue("l sends again", Streams.waitFor(5000) { recorder.of(0).size > smallCount })
    assertTrue("from a keyframe", recorder.of(0)[smallCount].keyframe)
    assertTrue(recorder.stopped.isEmpty())
  }

  // Review focus 4, Task 9's `a keyframe request makes the next frame a
  // keyframe`. The request goes to the codec at once, and the codec makes a
  // keyframe of the next picture it starts on: one already drawn and
  // waiting in it, or the next drawn. So among the pictures that come out
  // after the request, the first ones are those the codec had finished or
  // was encoding (its pipeline, at most PIPELINE here), then the keyframe.
  // Fails if no keyframe follows the request, it comes later than the
  // pipeline allows, there is more than one, or the other layer gets one.
  fun test_a_keyframe_request_makes_the_next_frame_a_keyframe() {
    val sender = started()
    assertTrue("m runs past its first keyframe", Streams.waitFor(5000) { recorder.of(1).count { !it.keyframe } >= 5 })
    val main = sender.encoders()[1]!!
    val before = main.keyframes
    val smallKeyframes = recorder.of(0).count { it.keyframe }
    sender.keyframe(1)
    assertTrue("the request reached the codec", Streams.waitFor(2000) { main.keyframeAskedAfter >= 0 })
    val asked = main.keyframeAskedAfter
    assertTrue("pictures came out after it", Streams.waitFor(5000) { main.pictures >= asked + PIPELINE + 2 })
    val after = recorder.of(1).drop(asked)
    android.util.Log.i("OpencordCamera", "keyframe asked after picture $asked; then: ${after.take(8).map { if (it.keyframe) "K" else "P" }}")
    val at = after.indexOfFirst { it.keyframe }
    assertTrue("a keyframe follows the request", at >= 0)
    assertTrue("within the codec's pipeline (keyframe at $at)", at < PIPELINE)
    assertEquals("one keyframe more", before + 1, main.keyframes)
    assertEquals("with its SPS", 7, ParameterSets.firstNalType({ after[at].bytes[it] }, 0, after[at].bytes.size))
    assertEquals("the other layer wasn't asked", smallKeyframes, recorder.of(0).count { it.keyframe })
  }

  // Task 9's `switching cameras keeps the track`. The emulator has one
  // camera, so flip() has nowhere to go and the switch reopens the same
  // camera: fails if the sender's encoders change, it stops, or pictures
  // don't come again from the new camera session. A front/back flip on a
  // phone is owed to the end.
  fun test_switching_cameras_keeps_the_track() {
    val sender = started()
    val before = sender.encoders()
    assertFalse("one camera: nothing to flip to", sender.flip())
    val frames = sender.frames
    sender.switchTo(instrumentation.targetContext.getSystemService(android.hardware.camera2.CameraManager::class.java).cameraIdList.first())
    val count = recorder.of(1).size
    assertTrue("pictures again after the switch", Streams.waitFor(10_000) { sender.frames > frames + 10 && recorder.of(1).size > count + 5 })
    assertEquals("the same encoders", before, sender.encoders())
    assertTrue(before.all { it != null && !it.released })
    assertTrue("not ended", recorder.stopped.isEmpty())
  }

  // Review focus 2: fails if the background leaves the camera or an encoder
  // running, tells the core the camera ended, or the foreground doesn't
  // start encoding again from keyframes.
  fun test_the_background_stops_the_camera_and_the_foreground_starts_it_from_keyframes() {
    val sender = started()
    val old = sender.encoders()
    sender.setActive(false)
    assertTrue("encoders released", Streams.waitFor(2000) { old.all { it!!.released } })
    assertEquals(listOf(null, null), sender.encoders())
    val frames = sender.frames
    val count = recorder.pictures.size
    Thread.sleep(800)
    assertEquals("no camera pictures", frames, sender.frames)
    assertEquals("nothing sent", count, recorder.pictures.size)

    sender.setActive(true)
    assertTrue("both layers again", Streams.waitFor(10_000) { recorder.of(0).size > count / 2 && recorder.pictures.size > count + 6 })
    val after = synchronized(recorder.pictures) { recorder.pictures.drop(count) }
    for (layer in 0..1) assertTrue("layer $layer starts from a keyframe", after.first { it.layer == layer }.keyframe)
    assertTrue("the track never ended", recorder.stopped.isEmpty())
  }

  // Fails if the preview isn't drawn into while attached, or is still drawn
  // into after detach returned.
  fun test_the_preview_is_drawn_while_attached_and_never_after() {
    val output = Streams.Output()
    try {
      val sender = started()
      sender.attach(output.surface, 640, 480)
      assertTrue("the preview is drawn", Streams.waitFor(5000) { sender.previewFrames >= 5 })
      sender.detach(output.surface)
      val drawn = sender.previewFrames
      Thread.sleep(500)
      assertEquals(drawn, sender.previewFrames)
    } finally {
      sender?.stop()
      Thread.sleep(300)
      output.close()
    }
  }

  // Fails if a camera that can't encode isn't ended with the core told
  // why (reason 1, failed), so the app's button would stay on.
  fun test_an_encoder_that_cant_start_ends_the_camera_and_says_why() {
    val sender = CameraSender(8, listOf(LayerSpec(99_000, 99_000, 30, 500_000)), instrumentation.targetContext, recorder)
    this.sender = sender
    sender.start()
    val told = Streams.waitFor(10_000) { recorder.stopped.isNotEmpty() }
    assertTrue("told (${recorder.stopped})", told)
    assertEquals(listOf("8 1 The camera's encoder could not start."), recorder.stopped)
    assertTrue(recorder.pictures.isEmpty())
  }

  // Fails if a sender the core stopped tells the core it ended, or keeps
  // sending.
  fun test_stopping_ends_quietly() {
    val sender = started()
    sender.stop()
    val old = sender.encoders()
    assertTrue(Streams.waitFor(2000) { old.all { it == null || it.released } })
    Thread.sleep(500)
    val count = recorder.pictures.size
    Thread.sleep(500)
    assertEquals(count, recorder.pictures.size)
    assertTrue(recorder.stopped.isEmpty())
  }

  // Fails if a camera stopped before it opened stays open: the thread
  // quit before onOpened, so the late device was never closed and the
  // camera stayed taken (by this app) until it died.
  fun test_stopping_before_the_camera_opens_closes_it() {
    val manager = instrumentation.targetContext.getSystemService(CameraManager::class.java)
    val available = ConcurrentHashMap<String, Boolean>()
    val callback =
      object : CameraManager.AvailabilityCallback() {
        override fun onCameraAvailable(cameraId: String) {
          available[cameraId] = true
        }

        override fun onCameraUnavailable(cameraId: String) {
          available[cameraId] = false
        }
      }
    manager.registerAvailabilityCallback(callback, Handler(Looper.getMainLooper()))
    try {
      val cameraId = manager.cameraIdList.first()
      assertTrue("the camera is free first", Streams.waitFor(3_000) { available[cameraId] == true })
      val sender = CameraSender(9, layers, instrumentation.targetContext, recorder)
      sender.start()
      sender.stop()
      // The open happens anyway; then it must be closed again.
      Thread.sleep(1_500)
      assertTrue("the camera is free again (${available[cameraId]})", Streams.waitFor(5_000) { available[cameraId] == true })
      assertTrue(recorder.stopped.isEmpty())
    } finally {
      manager.unregisterAvailabilityCallback(callback)
    }
  }

  // Fails if a preview going away while the sender's thread is busy makes
  // GL calls on the caller's thread (where the camera's context isn't
  // current): it must give up, and leave the drawing to the sender.
  fun test_a_detach_while_the_thread_is_busy_never_draws_off_its_thread() {
    val sender = started()
    val texture = SurfaceTexture(0).apply { setDefaultBufferSize(64, 64) }
    val surface = Surface(texture)
    try {
      sender.attach(surface, 64, 64)
      assertTrue(Streams.waitFor(5_000) { sender.previewAttached() })
      val release = CountDownLatch(1)
      sender.holdThread(release)
      Thread.sleep(100)

      val began = System.nanoTime()
      sender.detach(surface)
      val tookMs = (System.nanoTime() - began) / 1_000_000

      // Still held: the preview was not let go on this thread (reading it
      // here waits out the busy thread, then reads the field).
      val attachedMeanwhile = sender.previewAttached()
      release.countDown()
      assertTrue("it gave up after its wait ($tookMs ms)", tookMs in 1_500..4_000)
      assertTrue("still attached while the thread was busy: nothing ran off it", attachedMeanwhile)
      // The detach it posted runs on the sender's thread once it is free.
      assertTrue(Streams.waitFor(3_000) { !sender.previewAttached() })
    } finally {
      surface.release()
      texture.release()
    }
  }
}
