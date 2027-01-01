import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:opencord/app.dart';
import 'package:opencord/core/model/misc.dart';
import 'package:opencord/core/model/stream.dart';
import 'package:opencord/core/model/video.dart';
import 'package:opencord/core/providers/providers.dart';
import 'package:opencord/core/settings/app_settings.dart';
import 'package:opencord/features/members/member_avatar.dart';
import 'package:opencord/features/popout/popout_chrome.dart';
import 'package:opencord/features/popout/popout_session.dart';
import 'package:opencord/features/voice/voice_controls.dart';
import 'package:opencord/features/voice/voice_tile.dart';
import 'package:opencord/features/voice/voice_tile_menu.dart';
import 'package:opencord/ui/theme/oc_colors.dart';
import 'package:opencord/ui/theme/oc_metrics.dart';
import 'package:opencord/ui/theme/oc_theme.dart';

/// A pop-out window's own app: the member's tile as large as the window,
/// in the app's theme.
class PopoutWindow extends ConsumerWidget {
  const PopoutWindow({super.key, required this.session});

  final PopoutSession session;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = ref.watch(appSettingsProvider.select((s) => s.theme));
    return MaterialApp(
      title: session.request.title,
      debugShowCheckedModeBanner: false,
      theme: buildTheme(OcColors.light),
      darkTheme: buildTheme(OcColors.dark),
      themeMode: switch (theme) {
        ThemePreference.system => ThemeMode.system,
        ThemePreference.dark => ThemeMode.dark,
        ThemePreference.light => ThemeMode.light,
      },
      themeAnimationDuration: Duration.zero,
      builder: (context, child) => AppMedia(child: child!),
      home: PopoutChrome(
        session: session,
        child: PopoutPage(session: session),
      ),
    );
  }
}

/// What a pop-out window shows: one member of the call, or their screen.
class PopoutPage extends ConsumerStatefulWidget {
  const PopoutPage({super.key, required this.session});

  final PopoutSession session;

  @override
  ConsumerState<PopoutPage> createState() => _PopoutPageState();
}

class _PopoutPageState extends ConsumerState<PopoutPage> {
  late final VideoWantsNotifier _wants;
  late final PopoutNotifier _popouts;
  bool _closing = false;

  @override
  void initState() {
    super.initState();
    _wants = ref.read(videoWantsProvider.notifier);
    _popouts = ref.read(popoutProvider.notifier);
  }

  @override
  void dispose() {
    final wants = _wants;
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => wants.removeWindow(this),
    );
    super.dispose();
  }

  /// Whoever it showed has left the call, or stopped sharing: nothing is
  /// left to show.
  void _closeWindow() {
    if (_closing) return;
    _closing = true;
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => _popouts.close(widget.session.id),
    );
  }

  /// After layout, when the tile's size is known.
  void _report(List<VideoWant> wants) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _wants.setWindow(this, wants);
    });
  }

  @override
  Widget build(BuildContext context) {
    final request = widget.session.request;
    final server = request.server;
    final userId = request.userId;
    final screen = request.screen;
    final colors = context.oc;
    final participant = ref.watch(
      voiceProvider(server).select(
        (voice) => (voice[request.channel] ?? const <VoiceParticipant>[])
            .where((participant) => participant.userId == userId)
            .firstOrNull,
      ),
    );
    if (participant == null || (screen && !participant.screensharing)) {
      _closeWindow();
      return ColoredBox(color: colors.chat);
    }
    final serverData = ref.watch(
      serverProvider(server).select((state) => state.data),
    );
    final self = serverData?.self.id;
    final own = userId == self;
    final feeds = ref.watch(videoFeedsProvider);
    final streams = ref.watch(streamsProvider(server));
    final watching = ref.watch(watchingProvider);
    final ownShare = ref.watch(ownScreenShareProvider);
    final speaking = ref.watch(speakingProvider(server)).contains(userId);
    final sound = ref.watch(soundPlaysProvider(server))[userId];
    final call = ref.watch(callUserAudioProvider);
    final audio = call.serverKey == server ? call.users[userId] : null;
    final LiveStream? stream = screen && !own
        ? streams.values
              .where(
                (stream) =>
                    stream.userId == userId &&
                    stream.channelId == request.channel,
              )
              .firstOrNull
        : null;
    final watched = stream != null && watching.contains(stream.key);
    final VideoFeed? video = !screen
        ? feeds.of(userId, self: self)
        : own
        ? ownShare?.preview
        : watched
        ? feeds.screens[userId]
        : null;
    final author = serverData?.authorOf(userId);
    final member = serverData?.members[userId];
    final pixels = MediaQuery.devicePixelRatioOf(context);

    return Scaffold(
      backgroundColor: colors.chat,
      body: Padding(
        padding: const EdgeInsets.all(OcSpace.s8),
        child: LayoutBuilder(
          builder: (context, constraints) {
            _report([
              if (video != null)
                VideoWant(
                  trackId: video.trackId,
                  width: (constraints.maxWidth * pixels).round(),
                  height: (constraints.maxHeight * pixels).round(),
                ),
            ]);
            return VoiceTileView(
              userId: userId,
              name: author?.name ?? request.name,
              picture: avatarImage(ref, server, author?.avatarHash),
              screen: screen,
              muted: participant.muted || participant.serverMuted,
              deafened: participant.deafened || participant.serverDeafened,
              serverMuted: participant.serverMuted,
              serverDeafened: participant.serverDeafened,
              mutedHere: screen
                  ? watched && (audio?.streamMuted ?? false)
                  : audio?.muted ?? false,
              camera: participant.camera,
              paused: screen
                  ? participant.screenPaused
                  : participant.cameraPaused,
              video: video,
              speaking: speaking,
              sound: screen ? null : sound,
              watching: watched,
              onWatch: stream != null && !watched
                  ? () => watchStream(context, ref, stream.key)
                  : null,
              onSecondaryTap: voiceTileMenu(
                context: context,
                ref: ref,
                server: server,
                channel: request.channel,
                userId: userId,
                name: request.name,
                screen: screen,
                member: member,
                stream: stream,
                watched: watched,
                inWindow: true,
              ),
            );
          },
        ),
      ),
    );
  }
}
