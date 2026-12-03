package dev.opencord.videoview

import junit.framework.TestCase
import java.nio.ByteBuffer

// The shim with a fake bridge: the core isn't in this test's APK, so the
// callbacks are called the way the core calls them (from a native thread
// the Java VM doesn't know) by the shim's test entry points.
class BridgeJniTest : TestCase() {
  private class Fake(private val lend: Boolean) : Bridge.Target {
    val calls = ArrayList<String>()
    val buffer: ByteBuffer = ByteBuffer.allocateDirect(1024)
    var received: ByteArray? = null

    override fun releaseView(viewId: Long) {
      calls += "release $viewId"
    }

    override fun obtain(viewId: Long, keyframe: Boolean, size: Int): ByteBuffer? {
      calls += "obtain $viewId $keyframe $size"
      return if (lend) buffer else null
    }

    override fun submit(viewId: Long, buffer: ByteBuffer, keyframe: Boolean, timestamp90k: Int, size: Int) {
      calls += "submit $viewId ${buffer === this.buffer} $keyframe ${timestamp90k.toUInt()} $size"
      received = ByteArray(size).also { buffer.duplicate().apply { position(0) }.get(it) }
    }
  }

  private lateinit var previous: Bridge.Target

  override fun setUp() {
    assertTrue("the shim loads", Bridge.loadShim())
    previous = Bridge.target
  }

  override fun tearDown() {
    Bridge.target = previous
  }

  // Fails if the access unit doesn't reach the view's decoder through the
  // shim, intact and with its view, keyframe flag and the RTP clock's full
  // 32 bits (above 2^31 here).
  fun test_decode_reaches_the_views_decoder() {
    val fake = Fake(lend = true)
    Bridge.target = fake
    val bytes = byteArrayOf(0, 0, 0, 1, 0x67, 1, 2, 3, 0, 0, 1, 0x65, 9, 8, 7)
    Bridge.nativeTestDecode(42, true, 0xF000_0000.toInt(), bytes)
    assertEquals(listOf("obtain 42 true 15", "submit 42 true true 4026531840 15"), fake.calls)
    assertTrue(bytes.contentEquals(fake.received))
  }

  // Fails if a dropped picture (no decoder, or one waiting for a keyframe)
  // is still copied and submitted.
  fun test_a_dropped_picture_is_not_submitted() {
    val fake = Fake(lend = false)
    Bridge.target = fake
    Bridge.nativeTestDecode(42, false, 3000, byteArrayOf(0, 0, 1, 0x41, 1))
    assertEquals(listOf("obtain 42 false 5"), fake.calls)
  }

  // Fails if view ids aren't above 0 and new each time, or if a released
  // view doesn't reach the tiles.
  fun test_views_are_numbered_and_released() {
    val fake = Fake(lend = false)
    Bridge.target = fake
    val first = Bridge.nativeTestCreateView()
    val second = Bridge.nativeTestCreateView()
    assertTrue(first > 0)
    assertTrue(second > first)
    Bridge.nativeTestReleaseView(first)
    assertEquals(listOf("release $first"), fake.calls)
  }

  // Fails if a build without the core crashes instead of drawing nothing.
  fun test_without_a_core_install_says_no() {
    assertFalse(Bridge.install())
  }

  private class FakeSenders : Bridge.Senders {
    val calls = ArrayList<String>()

    override fun startSender(senderId: Long, kind: Int, layers: List<LayerSpec>): Int {
      calls += "start $senderId $kind $layers"
      return if (kind == 0) 0 else -1
    }

    override fun encode(senderId: Long, mask: Int, bitrates: IntArray, fpsScale: Float, sizeScale: Float) {
      calls += "encode $senderId $mask ${bitrates.toList()} $fpsScale $sizeScale"
    }

    override fun keyframe(senderId: Long, layer: Int) {
      calls += "keyframe $senderId $layer"
    }

    override fun stopSender(senderId: Long) {
      calls += "stop $senderId"
    }
  }

  // Task 9. Fails if the core's sender callbacks, called from a thread the
  // Java VM doesn't know, don't reach the senders with their layers in
  // order, their mask and bitrates by layer, and their answer back.
  fun test_the_cores_sender_calls_reach_the_senders() {
    val previous = Bridge.senders
    val fake = FakeSenders()
    Bridge.senders = fake
    try {
      val answer =
        Bridge.nativeTestStartSender(9, 0, intArrayOf(320, 640), intArrayOf(180, 360), intArrayOf(15, 30), intArrayOf(150_000, 500_000))
      assertEquals(0, answer)
      assertEquals(-1, Bridge.nativeTestStartSender(10, 1, intArrayOf(1280), intArrayOf(720), intArrayOf(30), intArrayOf(1)))
      Bridge.nativeTestEncode(9, 0b10, intArrayOf(0, 400_000), 1f, 0.5f)
      Bridge.nativeTestKeyframe(9, 1)
      Bridge.nativeTestStopSender(9)
      assertEquals(
        listOf(
          "start 9 0 [LayerSpec(width=320, height=180, fps=15, maxBitrate=150000), LayerSpec(width=640, height=360, fps=30, maxBitrate=500000)]",
          "start 10 1 [LayerSpec(width=1280, height=720, fps=30, maxBitrate=1)]",
          "encode 9 2 [0, 400000] 1.0 0.5",
          "keyframe 9 1",
          "stop 9",
        ),
        fake.calls,
      )
    } finally {
      Bridge.senders = previous
    }
  }

  // Fails if a keyframe's SPS and PPS don't go before it, or a picture is
  // read from the wrong place in the encoder's buffer.
  fun test_a_pushed_keyframe_gets_its_parameter_sets_first() {
    val buffer = ByteBuffer.allocateDirect(16)
    buffer.put(byteArrayOf(9, 9, 0, 0, 1, 0x65, 1, 2))
    val config = byteArrayOf(0, 0, 0, 1, 0x67, 5, 0, 0, 0, 1, 0x68, 6)
    val picture = byteArrayOf(0, 0, 1, 0x65, 1, 2)
    assertTrue((config + picture).contentEquals(Bridge.nativeTestJoin(config, buffer, 2, 6)))
    assertTrue(picture.contentEquals(Bridge.nativeTestJoin(null, buffer, 2, 6)))
    assertEquals("past the buffer: nothing", 0, Bridge.nativeTestJoin(null, buffer, 12, 6).size)
  }
}
