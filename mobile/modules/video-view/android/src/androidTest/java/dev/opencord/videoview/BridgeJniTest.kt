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
}
