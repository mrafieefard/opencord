// In the AFK channel you can only listen (D107): the buttons that send
// something are greyed out, deafen still works.

import 'package:flutter_test/flutter_test.dart';
import 'package:opencord/core/model/channel.dart';
import 'package:opencord/core/providers/providers.dart';

import '../../support/app.dart';

/// The first server's first voice channel, made its AFK channel.
Future<(String, Channel)> _afkChannel(WidgetTester tester, MockApp app) async {
  final server = app.repository.servers.first.key;
  final data = app.read(serverProvider(server)).data!;
  final channel = data.channels.values.firstWhere(
    (channel) => channel.kind == ChannelKind.voice,
  );
  final saved = app.repository.updateVoiceSettings(
    server,
    data.voiceSettings.copyWith(afkChannelId: () => channel.id),
  );
  await tester.pumpAndSettle();
  await saved;
  return (server, channel);
}

void main() {
  testWidgets('the microphone and camera are off in the AFK channel', (
    tester,
  ) async {
    final app = await MockApp.pump(tester);
    final (server, channel) = await _afkChannel(tester, app);
    final session = app.read(voiceSessionProvider.notifier);
    await session.join(server, channel.id);
    await tester.pump(const Duration(seconds: 1));

    expect(app.read(inAfkChannelProvider), isTrue);
    expect(find.byTooltip(afkHint), findsWidgets);

    await session.toggleMute();
    await session.toggleCamera();
    await tester.pump();
    var voice = app.read(voiceSessionProvider);
    expect((voice.muted, voice.camera), (false, false));

    await session.toggleDeafen();
    await tester.pump();
    voice = app.read(voiceSessionProvider);
    expect(voice.deafened, isTrue);

    await session.leave();
    await tester.pump(const Duration(seconds: 1));
    expect(app.read(inAfkChannelProvider), isFalse);
    await app.dispose(tester);
  });

  testWidgets('leaving the AFK setting gives the microphone back', (
    tester,
  ) async {
    final app = await MockApp.pump(tester);
    final (server, channel) = await _afkChannel(tester, app);
    await app.read(voiceSessionProvider.notifier).join(server, channel.id);
    await tester.pump(const Duration(seconds: 1));

    final data = app.read(serverProvider(server)).data!;
    final saved = app.repository.updateVoiceSettings(
      server,
      data.voiceSettings.copyWith(afkChannelId: () => null),
    );
    await tester.pumpAndSettle();
    await saved;

    expect(app.read(inAfkChannelProvider), isFalse);
    expect(find.byTooltip(afkHint), findsNothing);
    await app.read(voiceSessionProvider.notifier).leave();
    await tester.pump(const Duration(seconds: 1));
    await app.dispose(tester);
  });
}
