package dev.opencord.videoview

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Test

class ScreenPlanTest {
  // screen_layers for a 1080x2400 phone held upright, capped at 720p's
  // pixels: l then h.
  private val low = LayerSpec(286, 640, 30, 600_000)
  private val main = LayerSpec(642, 1432, 30, 2_500_000)

  private class Recorded {
    val steps = ArrayList<String>()
    var finished: ScreenConsentFlow.Ready? = null
    var finishedWith = 0

    fun flow(): ScreenConsentFlow =
      ScreenConsentFlow(
        askPerson = { steps += "ask" },
        startServiceType = { steps += "service on" },
        stopServiceType = { steps += "service off" },
        finish = {
          steps += if (it == null) "finish null" else "finish ready"
          finished = it
          finishedWith++
        },
      )
  }

  // Fails if the voice service is asked for the mediaProjection type before
  // the person said yes, or at all when they said no (Android 14 refuses
  // the type without consent, and a refused type ends the call's
  // foreground service), or the app hears "ready" before the service has
  // the type (the projection can't be made before it).
  @Test
  fun the_service_starts_its_projection_type_only_after_consent() {
    val refused = Recorded()
    val no = refused.flow()
    assertTrue(no.begin())
    no.answered(0, null) // RESULT_CANCELED
    assertEquals(listOf("ask", "finish null"), refused.steps)

    val consented = Recorded()
    val yes = consented.flow()
    yes.begin()
    assertEquals(listOf("ask"), consented.steps)
    yes.answered(ScreenConsentFlow.RESULT_OK, "intent")
    assertEquals(listOf("ask", "service on"), consented.steps)
    yes.serviceAnswered(true)
    assertEquals(listOf("ask", "service on", "finish ready"), consented.steps)
  }

  // Fails if a consent is used twice (Android 14: once per projection), or
  // a refused service type leaves the consent usable.
  @Test
  fun a_consent_is_taken_once_and_a_refused_service_gives_none() {
    val recorded = Recorded()
    val flow = recorded.flow()
    flow.begin()
    flow.answered(ScreenConsentFlow.RESULT_OK, "intent")
    flow.serviceAnswered(true)
    val taken = flow.take()
    assertSame(recorded.finished, taken)
    assertEquals("intent", taken!!.data)
    assertNull(flow.take())

    val refusedService = Recorded()
    val other = refusedService.flow()
    other.begin()
    other.answered(ScreenConsentFlow.RESULT_OK, "intent")
    other.serviceAnswered(false)
    assertEquals(listOf("ask", "service on", "service off", "finish null"), refusedService.steps)
    assertNull(other.take())
  }

  // Fails if an unused consent keeps the service's type (cancel after the
  // core refused the share), if cancelling with the dialog up loses its
  // answer, or a second ask while one is up is allowed.
  @Test
  fun cancelling_lets_the_type_go_and_one_ask_at_a_time() {
    val recorded = Recorded()
    val flow = recorded.flow()
    flow.begin()
    assertFalse(flow.begin())
    flow.cancel()
    assertEquals(ScreenConsentFlow.State.ASKING, flow.state)
    flow.answered(ScreenConsentFlow.RESULT_OK, "intent")
    flow.serviceAnswered(true)
    flow.cancel()
    assertEquals(listOf("ask", "service on", "finish ready", "service off"), recorded.steps)
    assertNull(flow.take())
    assertEquals(1, recorded.finishedWith)
  }

  // Fails if a layer's encoder gets an odd size (encoders refuse them), the
  // capture isn't the main layer's size, or the transport's cuts reach the
  // low layer.
  @Test
  fun layers_encode_at_even_sizes_and_only_the_main_one_is_cut() {
    val specs = listOf(low, main)
    assertEquals(642 to 1432, ScreenLayers.capture(specs))
    assertEquals(286 to 640, ScreenLayers.size(low, main = false, sizeScale = 0.25f))
    assertEquals(642 to 1432, ScreenLayers.size(main, main = true, sizeScale = 1f))
    // A quarter of the pixels: half of each side (321 down to even).
    assertEquals(320 to 716, ScreenLayers.size(main, main = true, sizeScale = 0.25f))
    assertEquals(2 to 2, ScreenLayers.size(LayerSpec(3, 1, 30, 1), main = true, sizeScale = 1f))
    assertEquals(15, ScreenLayers.fps(main, main = true, fpsScale = 0.5f))
    assertEquals(30, ScreenLayers.fps(low, main = false, fpsScale = 0.5f))
    assertEquals(1, ScreenLayers.fps(main, main = true, fpsScale = 0f))
    assertTrue(ScreenLayers.isMain(1, 2))
    assertFalse(ScreenLayers.isMain(0, 2))
    assertNull(ScreenLayers.capture(emptyList()))
    // The capture renders at the screen's density scaled to its width.
    assertEquals(256, ScreenLayers.densityDpi(screenDpi = 420, screenWidth = 1080, captureWidth = 660))
  }

  // Fails if the sound is offered below Android 10 (no playback capture),
  // captured without the microphone permission it needs, or when not asked.
  @Test
  fun the_sound_is_offered_from_android_10_and_needs_the_microphone() {
    assertFalse(ScreenSound.offered(28))
    assertTrue(ScreenSound.offered(29))
    assertTrue(ScreenSound.captures(asked = true, sdk = 34, recordAudioGranted = true))
    assertFalse(ScreenSound.captures(asked = true, sdk = 34, recordAudioGranted = false))
    assertFalse(ScreenSound.captures(asked = false, sdk = 34, recordAudioGranted = true))
    assertFalse(ScreenSound.captures(asked = true, sdk = 28, recordAudioGranted = true))
    assertEquals(4, ScreenSenders.support(28))
    assertEquals(12, ScreenSenders.support(29))
    // 10 ms of 48 kHz float stereo.
    assertEquals(480 * 2 * 4, ScreenSound.BLOCK_BYTES)
  }
}
