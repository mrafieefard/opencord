import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:opencord/core/model/network.dart';
import 'package:opencord/core/providers/providers.dart';
import 'package:opencord/core/repository/repository.dart';
import 'package:opencord/ui/theme/oc_icons.dart';

/// Shows a notice from the server [serverKey] as a message. A notice with
/// a button runs its action for that server, not for the one in front.
void showServerNotice(Ref ref, String serverKey, ServerNotice notice) {
  final message = '${notice.title}. ${notice.body}';
  final audio = ref.read(audioNoticeProvider.notifier);
  switch (notice.action) {
    case NoticeAction.none:
      audio.show(message);
    case NoticeAction.turnOnLocalVoice:
      audio.show(
        message,
        actionLabel: 'Turn on local voice',
        actionIcon: OcIcons.dns,
        onAction: () => _turnOnLocalVoice(ref, serverKey),
      );
  }
}

Future<void> _turnOnLocalVoice(Ref ref, String serverKey) async {
  try {
    await ref.read(repositoryProvider).updateHostingSettings(serverKey, {
      'voice.local': 'true',
    });
  } on RepoException catch (error) {
    ref.read(audioNoticeProvider.notifier).show(error.message);
  }
}
