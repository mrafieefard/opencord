package dev.opencord.videoview

import dev.opencord.videoview.SenderLayers.Change
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class SenderPlanTest {
  // phone_camera_layers(640, 360): l then m.
  private val layers = listOf(LayerSpec(320, 180, 15, 150_000), LayerSpec(640, 360, 30, 500_000))

  @Test
  fun every_layer_starts_wanted_at_its_ceiling() {
    val plan = SenderLayers(layers)
    assertTrue(plan.wanted(0) && plan.wanted(1))
    assertEquals(150_000, plan.bitrate(0))
    assertEquals(500_000, plan.bitrate(1))
  }

  // Review focus 4. Fails if a layer that leaves the mask isn't stopped, or
  // one that comes back isn't started again.
  @Test
  fun an_unwanted_layer_stops_and_a_wanted_one_starts_again() {
    val plan = SenderLayers(layers)
    assertEquals(listOf(Change.Stop(0)), plan.encode(0b10, intArrayOf(0, 400_000)).filterIsInstance<Change.Stop>())
    assertFalse(plan.wanted(0))
    assertEquals(listOf(Change.Start(0, 100_000)), plan.encode(0b11, intArrayOf(100_000, 400_000)))
    assertEquals(listOf(Change.Stop(0), Change.Stop(1)), plan.encode(0, intArrayOf(0, 0)))
  }

  @Test
  fun a_new_bitrate_is_set_and_capped_at_the_layers_ceiling() {
    val plan = SenderLayers(layers)
    assertEquals(listOf(Change.Bitrate(1, 300_000)), plan.encode(0b11, intArrayOf(150_000, 300_000)))
    assertEquals(emptyList<Change>(), plan.encode(0b11, intArrayOf(150_000, 300_000)))
    assertEquals(listOf(Change.Bitrate(1, 500_000)), plan.encode(0b11, intArrayOf(150_000, 9_000_000)))
  }

  @Test
  fun a_mask_bit_beyond_the_layers_is_ignored() {
    val plan = SenderLayers(layers)
    assertEquals(emptyList<Change>(), plan.encode(0b111, intArrayOf(150_000, 500_000, 1)))
  }

  // Fails if a 15 fps layer takes more than every second picture of a
  // 30 fps camera, or drops pictures to a jittery camera.
  @Test
  fun a_15_fps_layer_takes_every_second_picture_of_a_30_fps_camera() {
    val pacer = FramePacer(15)
    val taken = (0 until 30).filter { pacer.due(it * 33_333_333L + (if (it % 3 == 0) 3_000_000L else 0L)) }
    assertEquals(15, taken.size)
    val all = FramePacer(30)
    assertEquals(30, (0 until 30).count { all.due(it * 33_333_333L + (if (it % 2 == 0) 4_000_000L else 0L)) })
  }

  @Test
  fun a_keyframe_needs_its_parameter_sets_unless_it_starts_with_them() {
    val idr = byteArrayOf(0, 0, 0, 1, 0x65, 1, 2)
    val withSps = byteArrayOf(9, 9, 0, 0, 1, 0x67, 1)
    assertEquals(5, ParameterSets.firstNalType({ idr[it] }, 0, idr.size))
    assertEquals(7, ParameterSets.firstNalType({ withSps[it] }, 2, withSps.size - 2))
    assertEquals(-1, ParameterSets.firstNalType({ idr[it] }, 4, 3))
    assertTrue(ParameterSets.needed(true, 5))
    assertFalse(ParameterSets.needed(true, 7))
    assertFalse(ParameterSets.needed(false, 1))
  }

  @Test
  fun a_phone_held_upright_encodes_portrait() {
    // A back camera at 90 degrees (most phones), landscape buffers.
    assertTrue(Orientation.portrait(90, 0, 1280, 720))
    assertFalse(Orientation.portrait(90, 90, 1280, 720))
    assertTrue(Orientation.portrait(270, 180, 1280, 720))
    // A tablet whose natural orientation is landscape.
    assertFalse(Orientation.portrait(0, 0, 1280, 720))
    assertEquals(360 to 640, Orientation.encodedSize(layers[1], portrait = true))
    assertEquals(320 to 180, Orientation.encodedSize(layers[0], portrait = false))
  }

  @Test
  fun the_capture_size_is_the_smallest_16_9_at_least_640_wide() {
    // The Pixel_7 emulator's PRIVATE sizes: no 640x360, so 1280x720.
    val emulator = listOf(160 to 120, 320 to 240, 640 to 480, 1280 to 720, 1856 to 1392, 176 to 144, 1024 to 768)
    assertEquals(1280 to 720, Orientation.captureSize(emulator))
    assertEquals(640 to 360, Orientation.captureSize(listOf(1920 to 1080, 640 to 360, 1280 to 720)))
    assertEquals(640 to 480, Orientation.captureSize(listOf(640 to 480, 1600 to 1200, 320 to 180)))
    assertEquals(320 to 240, Orientation.captureSize(listOf(320 to 240)))
    assertNull(Orientation.captureSize(emptyList()))
  }

  private fun sample(m: FloatArray, x: Float, y: Float): Pair<Float, Float> = Mat4(m).apply(x, y)

  private fun assertNear(expected: Pair<Float, Float>, actual: Pair<Float, Float>) {
    assertEquals(expected.first, actual.first, 1e-5f)
    assertEquals(expected.second, actual.second, 1e-5f)
  }

  @Test
  fun upright_and_the_same_shape_samples_the_picture_as_it_is() {
    val m = Orientation.textureTransform(0, 9f / 16f, 9f / 16f, mirrorOutput = false, unmirrorFront = false)
    assertArrayEquals(Mat4.identity().values, m, 1e-6f)
  }

  // Fails if the display's rotation turns the picture the wrong way: with
  // the display turned 90 degrees, the output's bottom-left samples the
  // natural picture's top-left and its bottom-right the natural
  // bottom-left (its content turned counter-clockwise).
  @Test
  fun a_turned_display_turns_where_the_output_samples() {
    val m = Orientation.textureTransform(90, 16f / 9f, 16f / 9f, mirrorOutput = false, unmirrorFront = false)
    assertNear(0f to 1f, sample(m, 0f, 0f))
    assertNear(0f to 0f, sample(m, 1f, 0f))
    assertNear(1f to 1f, sample(m, 0f, 1f))
    assertNear(0.5f to 0.5f, sample(m, 0.5f, 0.5f))
  }

  @Test
  fun a_wider_picture_is_cropped_from_the_middle() {
    // 4:3 seen, 16:9 wanted: the top and bottom go.
    val m = Orientation.textureTransform(0, 4f / 3f, 16f / 9f, mirrorOutput = false, unmirrorFront = false)
    assertNear(0f to 0.125f, sample(m, 0f, 0f))
    assertNear(1f to 0.875f, sample(m, 1f, 1f))
  }

  @Test
  fun the_front_camera_is_sent_unmirrored_and_previewed_mirrored() {
    val sent = Orientation.textureTransform(0, 1f, 1f, mirrorOutput = false, unmirrorFront = true)
    assertNear(1f to 0f, sample(sent, 0f, 0f))
    // The preview mirrors what is sent: Camera2's own mirror is kept.
    val preview = Orientation.textureTransform(0, 1f, 1f, mirrorOutput = true, unmirrorFront = true)
    assertNear(0f to 0f, sample(preview, 0f, 0f))
  }

  @Test
  fun the_camera_runs_at_up_to_30_fps_and_may_slow_to_15_in_the_dark() {
    assertEquals(15 to 30, CameraChoice.fpsRange(listOf(7 to 30, 15 to 30, 30 to 30, 15 to 15)))
    assertEquals(30 to 30, CameraChoice.fpsRange(listOf(30 to 30, 5 to 60)))
    assertEquals(10 to 30, CameraChoice.fpsRange(listOf(7 to 30, 10 to 30)))
    assertNull(CameraChoice.fpsRange(listOf(5 to 24)))
  }

  // switching cameras keeps the track (the choice part): fails if a flip
  // picks a camera facing the same way, or none when there is another.
  @Test
  fun a_flip_goes_to_the_camera_facing_the_other_way() {
    val cameras = listOf(CameraChoice.Camera("0", front = false), CameraChoice.Camera("1", front = true))
    assertEquals("1", CameraChoice.first(cameras)!!.id)
    assertEquals("0", CameraChoice.flipped(cameras, "1")!!.id)
    assertEquals("1", CameraChoice.flipped(cameras, "0")!!.id)
    // The emulator's one back camera: nothing to flip to.
    assertNull(CameraChoice.flipped(listOf(CameraChoice.Camera("1", front = false)), "1"))
  }
}
