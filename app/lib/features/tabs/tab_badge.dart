import 'package:flutter/widgets.dart';

import 'package:opencord/core/model/misc.dart';
import 'package:opencord/core/providers/voice_calls.dart';
import 'package:opencord/ui/theme/oc_colors.dart';
import 'package:opencord/ui/theme/oc_icons.dart';

/// A call tab's badge (voice tabs §3.1): its glyph, colour and the line it
/// adds to the tab's tooltip. [talkKey] names the push-to-talk key.
(IconData, Color, String) tabBadgeOf(
  VoiceCallsState calls,
  OwnCall call, {
  required OcColors colors,
  required bool pushToTalk,
  required bool talking,
  String talkKey = 'the talk key',
}) {
  if (call.reconnecting) {
    return (OcIcons.sync, colors.textMuted, 'Reconnecting');
  }
  if (calls.live?.tabId == call.tabId) {
    if (call.deafened) {
      return (OcIcons.headsetOff, colors.recording, 'You deafened this call');
    }
    if (call.muted) {
      return (OcIcons.micOff, colors.recording, 'You muted this call');
    }
    if (pushToTalk) {
      return talking
          ? (
              OcIcons.graphicEq,
              colors.voice,
              'Talking: only this call hears you',
            )
          : (
              OcIcons.mic,
              colors.textSecondary,
              'Hold $talkKey to talk in this call',
            );
    }
    return (OcIcons.graphicEq, colors.voice, 'Live: others hear you');
  }
  if (calls.hears(call)) {
    return (
      OcIcons.headphones,
      colors.voice,
      'You hear this call. Your mic stays with the front tab, so it sees you '
          'muted',
    );
  }
  if (call.hear) {
    return (
      OcIcons.headsetOff,
      colors.textMuted,
      'Set to Hear, but you are deafened',
    );
  }
  return (
    OcIcons.headsetOff,
    colors.textMuted,
    'Deafened while another tab is in front. Right-click to hear it',
  );
}

/// The tooltip's third line for the user's own [self] in a call whose camera
/// or screen share is paused, or null.
String? pauseLineOf(VoiceParticipant? self) =>
    switch ((self?.cameraPaused ?? false, self?.screenPaused ?? false)) {
      (true, true) => 'Camera and screen share paused',
      (true, false) => 'Camera paused',
      (false, true) => 'Screen share paused',
      (false, false) => null,
    };
