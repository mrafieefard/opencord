package dev.opencord.videoview

import android.Manifest
import android.annotation.SuppressLint
import android.content.Context
import android.content.pm.PackageManager
import android.graphics.Color
import android.media.AudioFormat
import android.media.AudioRecord
import android.media.MediaRecorder
import android.test.InstrumentationTestCase
import android.view.Surface
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.util.Collections

// The screen sender with a fake projection: the emulator's MediaProjection
// needs the system's consent dialog, which a test can't answer. The fake
// draws into the sender's surface as a VirtualDisplay would, and stops as
// the system would; the GL fan-out and the encoders are the real ones
// (software on the emulator). The sound test reads the emulator's
// microphone in place of the playback capture: grant it with
// `adb shell pm grant dev.opencord.videoview.test android.permission.RECORD_AUDIO`.
class ScreenSenderTest : InstrumentationTestCase() {
  class Picture(val layer: Int, val keyframe: Boolean, val width: Int, val height: Int)

  private class Recorder : Bridge.Sending {
    val pictures: MutableList<Picture> = Collections.synchronizedList(ArrayList())
    val stopped: MutableList<String> = Collections.synchronizedList(ArrayList())
    val sound: MutableList<Int> = Collections.synchronizedList(ArrayList())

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
      pictures += Picture(layer, keyframe, width, height)
    }

    override fun senderStopped(senderId: Long, reason: Int, message: String) {
      stopped += "$senderId $reason $message"
    }

    override fun pushScreenAudio(senderId: Long, samples: ByteBuffer, frames: Int) {
      sound += frames
    }

    fun of(layer: Int): List<Picture> = synchronized(pictures) { pictures.filter { it.layer == layer } }
  }

  /** Draws as a VirtualDisplay would, and stops as the system would. */
  private class FakeScreen(private val record: (() -> AudioRecord?)? = null) : ScreenSource {
    @Volatile var surface: Surface? = null
    @Volatile var size = 0 to 0
    @Volatile var stops = 0
    private var stopped: (() -> Unit)? = null

    override fun start(surface: Surface, width: Int, height: Int, densityDpi: Int, stopped: () -> Unit) {
      this.surface = surface
      this.size = width to height
      this.stopped = stopped
    }

    override fun sound(): AudioRecord? = record?.invoke()

    override fun stop() {
      stops++
    }

    fun draw(color: Int) {
      val surface = surface ?: return
      val canvas = surface.lockCanvas(null)
      canvas.drawColor(color)
      surface.unlockCanvasAndPost(canvas)
    }

    /** Android's Stop in the notification, or another app's projection. */
    fun systemStops() = stopped?.invoke()
  }

  // screen_layers' shape for a phone held upright, kept small for the
  // emulator's software encoders: l then h.
  private val layers = listOf(LayerSpec(240, 528, 30, 400_000), LayerSpec(480, 1056, 30, 1_500_000))
  private val recorder = Recorder()
  private var sender: ScreenSender? = null
  private val ended = Collections.synchronizedList(ArrayList<Long>())

  override fun tearDown() {
    sender?.stop()
    Thread.sleep(300)
  }

  private fun started(screen: FakeScreen, withSound: Boolean = false): ScreenSender {
    val sender = ScreenSender(7, layers, screen, recorder, withSound = withSound, onEnded = { ended += it.id })
    this.sender = sender
    sender.start()
    assertTrue("the projection starts", Streams.waitFor(5_000) { screen.surface != null })
    return sender
  }

  private fun drawUntilBothLayersSend(screen: FakeScreen) {
    var color = 0
    val sending =
      Streams.waitFor(15_000) {
        screen.draw(if (color++ % 2 == 0) Color.RED else Color.BLUE)
        Thread.sleep(40)
        recorder.of(0).size >= 2 && recorder.of(1).size >= 2
      }
    assertTrue("both layers send pictures (stopped ${recorder.stopped})", sending)
  }

  // Fails if the projection isn't made at the main layer's size, or a
  // layer isn't encoded at its own size from a first keyframe.
  fun test_both_layers_encode_the_screen_at_their_sizes() {
    val screen = FakeScreen()
    started(screen)
    assertEquals(480 to 1056, screen.size)
    drawUntilBothLayersSend(screen)

    for ((layer, spec) in layers.withIndex()) {
      val pictures = recorder.of(layer)
      assertTrue("layer $layer starts with a keyframe", pictures.first().keyframe)
      assertTrue("layer $layer at its size", pictures.all { it.width == spec.width && it.height == spec.height })
    }
  }

  // Fails if Android's Stop (the projection's onStop) doesn't end the
  // stream: the core must hear it (reason 0, with words for the person) so
  // it ends the stream on the server, and every encoder must be released.
  fun test_the_system_stopping_the_projection_ends_the_stream() {
    val screen = FakeScreen()
    val sender = started(screen)
    drawUntilBothLayersSend(screen)
    val encoders = sender.encoders().filterNotNull()
    assertEquals(2, encoders.size)

    screen.systemStops()

    assertTrue("the core hears it (${recorder.stopped})", Streams.waitFor(5_000) { recorder.stopped.isNotEmpty() })
    assertEquals(listOf("7 0 Screen sharing was stopped."), recorder.stopped.toList())
    assertTrue("encoders released", Streams.waitFor(5_000) { encoders.all { it.released } })
    assertEquals(1, screen.stops)
    assertEquals(listOf(7L), ended.toList())
  }

  // Fails if a screen that doesn't change leaves a keyframe request
  // unanswered (a viewer joining sees nothing until the screen moves).
  fun test_a_still_screen_answers_a_keyframe_request() {
    val screen = FakeScreen()
    val sender = started(screen)
    drawUntilBothLayersSend(screen)
    Thread.sleep(500)
    val before = recorder.of(1).count { it.keyframe }
    val redraws = sender.redraws

    sender.keyframe(1)

    val answered = Streams.waitFor(5_000) { recorder.of(1).count { it.keyframe } > before }
    assertTrue("a keyframe comes without a new picture (redraws ${sender.redraws - redraws})", answered)
    assertTrue(sender.redraws > redraws)
  }

  // Fails if the transport's size cut doesn't reach the main layer (a new
  // encoder at a quarter of the pixels, from a keyframe), or reaches the low one.
  fun test_the_main_layer_cut_in_size_starts_again_from_a_keyframe() {
    val screen = FakeScreen()
    val sender = started(screen)
    drawUntilBothLayersSend(screen)
    val first = sender.encoders()[1]

    sender.encode(0b11, intArrayOf(400_000, 1_000_000), 1f, 0.25f)

    val cut =
      Streams.waitFor(10_000) {
        screen.draw(Color.GREEN)
        Thread.sleep(40)
        recorder.of(1).any { it.width == 240 && it.height == 528 }
      }
    assertTrue("the main layer at 240x528", cut)
    assertNotSame(first, sender.encoders()[1])
    assertTrue(recorder.of(1).first { it.width == 240 }.keyframe)
    assertTrue(recorder.of(0).all { it.width == 240 && it.height == 528 })
  }

  // Fails if stopping as the core asked reports it back as ended by itself.
  fun test_stopping_ends_quietly() {
    val screen = FakeScreen()
    val sender = started(screen)
    drawUntilBothLayersSend(screen)

    sender.stop()

    assertTrue(Streams.waitFor(5_000) { ended.isNotEmpty() })
    assertTrue(recorder.stopped.isEmpty())
    assertEquals(1, screen.stops)
    // Stopped already: the system's later onStop changes nothing.
    screen.systemStops()
    Thread.sleep(200)
    assertTrue(recorder.stopped.isEmpty())
  }

  // Fails if a share asked for its sound doesn't hand 10 ms blocks to the
  // core while it runs, or keeps reading after it stopped.
  fun test_the_sound_goes_to_the_core_in_10_ms_blocks() {
    val context = instrumentation.targetContext
    assertEquals(
      "grant the microphone: adb shell pm grant dev.opencord.videoview.test android.permission.RECORD_AUDIO",
      PackageManager.PERMISSION_GRANTED,
      context.checkSelfPermission(Manifest.permission.RECORD_AUDIO),
    )
    val screen = FakeScreen(record = { microphone() })
    val sender = started(screen, withSound = true)

    assertTrue("sound blocks arrive (${recorder.sound.size})", Streams.waitFor(5_000) { recorder.sound.size >= 10 })
    assertTrue(recorder.sound.all { it == ScreenSound.BLOCK_FRAMES })
    sender.stop()
    assertTrue(Streams.waitFor(5_000) { ended.isNotEmpty() })
    val after = recorder.sound.size
    Thread.sleep(300)
    assertEquals(after, recorder.sound.size)
  }

  // Fails if a screen sender starts without the person's consent, if the
  // core's kinds don't reach the screen's senders, or the voice service
  // isn't told when the share is over.
  fun test_without_consent_no_screen_sender_starts() {
    val context = instrumentation.targetContext
    val screen = FakeScreen()
    val asked = Collections.synchronizedList(ArrayList<String>())
    var consent: ScreenSource? = null
    val previous = ScreenSenders.projections
    val previousContext = ScreenSenders.context
    val previousSending = Bridge.sending
    ScreenSenders.context = context
    Bridge.sending = recorder
    ScreenSenders.projections =
      object : ScreenSenders.Projections {
        override fun take(context: Context): ScreenSource? = consent.also { consent = null; asked += "take" }

        override fun ended(context: Context) {
          asked += "ended"
        }
      }
    try {
      assertEquals(-2, SenderRouter.startSender(40, 1, layers))
      consent = screen
      assertEquals(0, SenderRouter.startSender(41, 1, layers))
      assertTrue(Streams.waitFor(5_000) { screen.surface != null })
      SenderRouter.stopSender(41)
      assertTrue(Streams.waitFor(5_000) { asked.contains("ended") })
      assertEquals(listOf("take", "take", "ended"), asked.toList())
      assertEquals(1, screen.stops)
    } finally {
      ScreenSenders.projections = previous
      ScreenSenders.context = previousContext
      Bridge.sending = previousSending
    }
  }

  // Fails if the shim hands the core other floats than AudioRecord wrote,
  // or reads past a buffer too small for the frames it claims.
  fun test_the_shim_reads_the_sound_where_it_was_written() {
    assertTrue("the shim loads", Bridge.loadShim())
    val buffer = ByteBuffer.allocateDirect(4 * 4).order(ByteOrder.nativeOrder())
    buffer.asFloatBuffer().put(floatArrayOf(0.25f, -0.25f, 0.5f, -0.5f))

    assertEquals(listOf(0.25f, -0.25f, 0.5f, -0.5f), Bridge.nativeTestScreenAudio(buffer, 2).toList())
    assertEquals(0, Bridge.nativeTestScreenAudio(buffer, 3).size)
    assertEquals(0, Bridge.nativeTestScreenAudio(ByteBuffer.allocate(16), 2).size)
  }

  @SuppressLint("MissingPermission") // granted, as the test checks first
  private fun microphone(): AudioRecord {
    val format =
      AudioFormat.Builder()
        .setEncoding(AudioFormat.ENCODING_PCM_FLOAT)
        .setSampleRate(ScreenSound.SAMPLE_RATE)
        .setChannelMask(AudioFormat.CHANNEL_IN_STEREO)
        .build()
    return AudioRecord.Builder()
      .setAudioSource(MediaRecorder.AudioSource.MIC)
      .setAudioFormat(format)
      .setBufferSizeInBytes(ScreenSound.BLOCK_BYTES * 8)
      .build()
  }

  // Fails if a share replaced by a new one tells the voice service the
  // share is over: the service would drop the projection type the new
  // share runs under (Android 14 then stops its projection).
  fun test_a_replaced_share_keeps_the_service_type() {
    val context = instrumentation.targetContext
    val asked = Collections.synchronizedList(ArrayList<String>())
    val screens = listOf(FakeScreen(), FakeScreen())
    var next = 0
    val previous = ScreenSenders.projections
    val previousContext = ScreenSenders.context
    val previousSending = Bridge.sending
    ScreenSenders.context = context
    Bridge.sending = recorder
    ScreenSenders.projections =
      object : ScreenSenders.Projections {
        override fun take(context: Context): ScreenSource = screens[next++]

        override fun ended(context: Context) {
          asked += "ended"
        }
      }
    try {
      assertEquals(0, SenderRouter.startSender(50, 1, layers))
      assertTrue(Streams.waitFor(5_000) { screens[0].surface != null })
      assertEquals(0, SenderRouter.startSender(51, 1, layers))
      assertTrue(Streams.waitFor(5_000) { screens[1].surface != null && screens[0].stops == 1 })
      Thread.sleep(300)
      assertEquals("the replaced share leaves the type alone", emptyList<String>(), asked.toList())

      SenderRouter.stopSender(51)
      assertTrue(Streams.waitFor(5_000) { asked.isNotEmpty() })
      assertEquals(listOf("ended"), asked.toList())
    } finally {
      ScreenSenders.projections = previous
      ScreenSenders.context = previousContext
      Bridge.sending = previousSending
    }
  }
}
