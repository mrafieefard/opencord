package dev.opencord.voiceservice

import android.content.pm.ServiceInfo
import org.junit.Assert.assertEquals
import org.junit.Test

class ServiceTypesTest {
  private val playback = ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PLAYBACK
  private val microphone = ServiceInfo.FOREGROUND_SERVICE_TYPE_MICROPHONE
  private val projection = ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PROJECTION

  // Fails if the mediaProjection type is claimed before the person's
  // consent: Android 14 then refuses the whole startForeground and the call
  // loses its foreground service. With consent, every type the call had
  // stays.
  @Test
  fun the_service_starts_its_projection_type_only_after_consent() {
    assertEquals(playback or microphone, ServiceTypes.of(34, microphone = true, projecting = false))
    assertEquals(playback or microphone or projection, ServiceTypes.of(34, microphone = true, projecting = true))
    assertEquals(playback or projection, ServiceTypes.of(34, microphone = false, projecting = true))
  }

  // Fails if the microphone type is claimed where Android refuses it
  // (no RECORD_AUDIO) or doesn't have it (Android 10), or any type before
  // Android 10, where startForeground takes none.
  @Test
  fun types_follow_the_permission_and_the_system() {
    assertEquals(playback, ServiceTypes.of(34, microphone = false, projecting = false))
    assertEquals(playback, ServiceTypes.of(29, microphone = true, projecting = false))
    assertEquals(0, ServiceTypes.of(28, microphone = true, projecting = true))
  }
}
