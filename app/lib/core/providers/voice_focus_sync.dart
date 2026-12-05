import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:opencord/core/model/voice.dart';
import 'package:opencord/core/providers/voice_calls.dart';
import 'package:opencord/core/repository/repository.dart';

/// Tells the core which call hears and gets the microphone, and each
/// call's self flags, whenever that changes (voice tabs spec §5.2). Kept
/// alive by the shell.
final voiceFocusSyncProvider = Provider<void>((ref) {
  VoiceFocus? sent;
  void send(VoiceCallsState calls) {
    final focus = focusOf(calls);
    if (focus == sent) return;
    sent = focus;
    ref.read(repositoryProvider).setVoiceFocus(focus);
  }

  ref.listen(voiceCallsProvider, (_, calls) => send(calls));
  send(ref.read(voiceCallsProvider));
});
