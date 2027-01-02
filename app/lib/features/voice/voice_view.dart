import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:opencord/features/members/member_avatar.dart';
import 'package:opencord/core/model/misc.dart';
import 'package:opencord/core/model/permissions.dart';
import 'package:opencord/core/model/user.dart';
import 'package:opencord/core/model/video.dart';
import 'package:opencord/core/providers/providers.dart';
import 'package:opencord/core/settings/voice_view_prefs.dart';
import 'package:opencord/features/plugins/activity_tile.dart';
import 'package:opencord/features/voice/voice_controls.dart';
import 'package:opencord/features/shell/shell_keys.dart';
import 'package:opencord/features/shell/side_slot.dart';
import 'package:opencord/features/popout/popout_session.dart';
import 'package:opencord/features/voice/voice_focus.dart';
import 'package:opencord/features/voice/strip_toggle.dart';
import 'package:opencord/features/voice/voice_fullscreen.dart';
import 'package:opencord/features/voice/voice_layout.dart';
import 'package:opencord/features/voice/voice_tile.dart';
import 'package:opencord/features/voice/voice_tile_menu.dart';
import 'package:opencord/ui/motion/flip_box.dart';
import 'package:opencord/ui/motion/oc_spring.dart';
import 'package:opencord/ui/theme/oc_colors.dart';
import 'package:opencord/ui/theme/oc_metrics.dart';
import 'package:opencord/ui/theme/oc_text.dart';
import 'package:opencord/ui/widgets/oc_button.dart';
import 'package:opencord/ui/widgets/popover.dart';
import 'package:opencord/core/repository/repository.dart';
import 'package:opencord/ui/widgets/channel_glyph.dart';
import 'package:opencord/core/model/channel_kind.dart';

/// The main area for a voice channel (§4.10): its tiles and controls once
/// connected, a prompt to join before. Runs on mock data in Phase 1.
class VoiceView extends ConsumerWidget {
  const VoiceView({super.key, required this.channel});

  final ChannelRef channel;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (!ref.read(repositoryProvider).capabilities.voice) {
      return _ComingSoon(channel: channel);
    }
    // A call in another tab counts: this channel's call is the user's.
    final connected = ref.watch(
      voiceCallsProvider.select(
        (calls) => calls.inChannel(channel.server, channel.channel) != null,
      ),
    );
    final participants = ref.watch(
      voiceProvider(
        channel.server,
      ).select((voice) => voice[channel.channel] ?? const <VoiceParticipant>[]),
    );
    if (!connected) {
      return _JoinPrompt(channel: channel, participants: participants);
    }
    final stage = _Stage(channel: channel, participants: participants);
    // Focus mode with the others hidden: the large tile goes on down to the
    // dock's middle, which then lies over it.
    final focus = ref.watch(voiceFocusProvider(channel));
    final underDock =
        ref.watch(voiceStripHiddenProvider(channel)) && focus != null;
    // Fullscreen, the stage goes down to the page's bottom, and the dock
    // lies over it.
    final wholeStage = ref.watch(voiceFullscreenProvider);
    Widget content = Stack(
      children: [
        // The stage has the page down to the dock's strip (§5.14), which stays
        // empty while the dock is hidden, so no tile moves when it shows. Laid
        // out at the width main ends at, it ignores a pane on its way (§4.4).
        Positioned(
          left: 0,
          top: 0,
          right: 0,
          bottom: wholeStage
              ? 0
              : underDock
              ? VoiceDock.bottomGap + VoiceDock.height / 2 - focusPadding
              : VoiceDock.bottomGap + VoiceDock.height,
          child: KeyedSubtree(
            key: ShellKeys.stage,
            child: MainInnerWidth(child: stage),
          ),
        ),
        Positioned(
          left: 0,
          right: 0,
          bottom: VoiceDock.bottomGap,
          child: Align(
            alignment: Alignment.bottomCenter,
            child: VoiceControlBar(channel: channel),
          ),
        ),
        // At the bottom right, level with the dock.
        const Positioned(
          right: gridPadding,
          bottom:
              VoiceDock.bottomGap +
              (VoiceDock.height - VoiceFullscreenButton.size) / 2,
          child: VoiceFullscreenButton(),
        ),
      ],
    );
    if (VoiceDockActivity.maybeOf(context) == null) {
      content = VoiceDockActivityScope(child: content);
    }
    return content;
  }
}

/// The tiles: a grid, or one large with the rest in a strip (focus mode),
/// moving between the two on [FlipBox]es. Tiles showing video ask for it at
/// their size, which layout knows at once; nothing is asked for once the stage
/// is gone.
class _Stage extends ConsumerStatefulWidget {
  const _Stage({required this.channel, required this.participants});

  final ChannelRef channel;
  final List<VoiceParticipant> participants;

  @override
  ConsumerState<_Stage> createState() => _StageState();
}

class _StageState extends ConsumerState<_Stage> {
  late final VideoWantsNotifier _wants;

  /// Each tile on the stage, so it keeps its state and its video from the grid
  /// to the strip. A tile that left has none: it arrives again if it's back.
  final _tileKeys = <VoiceTileId, GlobalKey>{};

  @override
  void initState() {
    super.initState();
    _wants = ref.read(videoWantsProvider.notifier);
  }

  @override
  void dispose() {
    final wants = _wants;
    WidgetsBinding.instance.addPostFrameCallback((_) => wants.remove(this));
    super.dispose();
  }

  /// After layout, when every tile's size is known.
  void _report(List<VideoWant> wants) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _wants.set(this, wants);
    });
  }

  @override
  Widget build(BuildContext context) {
    final channel = widget.channel;
    final participants = widget.participants;
    final feeds = ref.watch(videoFeedsProvider);
    final self = ref.watch(
      serverProvider(channel.server).select((state) => state.data?.self.id),
    );
    final pixels = MediaQuery.devicePixelRatioOf(context);
    final serverData = ref.watch(
      serverProvider(channel.server).select((state) => state.data),
    );
    final members = serverData?.members ?? const <int, Member>{};
    final speaking = ref.watch(speakingProvider(channel.server));
    final sounds = ref.watch(soundPlaysProvider(channel.server));
    final call = ref.watch(callUserAudioProvider);
    final mutedHere = {
      if (call.serverKey == channel.server)
        for (final MapEntry(key: userId, value: audio) in call.users.entries)
          if (audio.muted) userId,
    };
    final streamMutedHere = {
      if (call.serverKey == channel.server)
        for (final MapEntry(key: userId, value: audio) in call.users.entries)
          if (audio.streamMuted) userId,
    };
    final focus = voiceFocusProvider(channel);
    final videoOnly = ref.watch(
      voiceViewPrefsProvider.select((prefs) => prefs.hideNonVideo),
    );
    // The call's activity sessions (plugins M3, §15.2), each a tile after
    // the people.
    final sessions = {
      for (final session
          in ref.watch(activitySessionsProvider(channel.server)).values)
        if (session.channelId == channel.channel) session.id: session,
    };
    final tiles = voiceTiles(
      participants,
      videoOnly: videoOnly,
      sessions: sessions.values,
    );
    final focused = switch (ref.watch(focus)) {
      final tile? when tiles.contains(tile) => tile,
      _ => null,
    };
    final byUser = {
      for (final participant in participants) participant.userId: participant,
    };
    final streams = ref.watch(streamsProvider(channel.server));
    final watching = ref.watch(watchingProvider);
    final ownShare = ref.watch(ownScreenShareProvider);
    final viewers = ref.watch(ownStreamViewersProvider);
    final wants = <VideoWant>[];
    _tileKeys.removeWhere((id, _) => !tiles.contains(id));
    final stripHidden = ref.watch(voiceStripHiddenProvider(channel));
    final fullscreen = ref.watch(voiceFullscreenProvider);
    // Leaving focus mode brings the others back for next time.
    if (stripHidden && focused == null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          ref.read(voiceStripHiddenProvider(channel).notifier).show();
        }
      });
    }
    final popouts = ref.watch(popoutProvider);
    // What moves the tiles, not a resize or a pane on its way.
    final generation = '${tiles.join(',')}|$focused|$stripHidden';
    // The picture a tile shows: a camera, or a screen being watched.
    VideoFeed? videoOf(VoiceTileId id) {
      final own = id.userId == self;
      final watched =
          id.screen &&
          !own &&
          streams.values.any(
            (stream) =>
                stream.userId == id.userId &&
                stream.channelId == channel.channel &&
                watching.contains(stream.key),
          );
      return switch (id) {
        (screen: false, :final userId, session: _) => feeds.of(
          userId,
          self: self,
        ),
        _ when own => ownShare?.preview,
        (screen: true, :final userId, session: _) when watched =>
          feeds.screens[userId],
        _ => null,
      };
    }

    // The shape of the video shown large, or a camera's without one.
    final focusedVideo = focused == null || focused.session != null
        ? null
        : videoOf(focused);
    final focusedAspect =
        focusedVideo == null ||
            focusedVideo.width <= 0 ||
            focusedVideo.height <= 0
        ? wideAspect
        : focusedVideo.width / focusedVideo.height;
    Widget tile(VoiceTileId id, Size size, {bool small = false}) {
      if (sessions[id.session] case final session?) {
        return FlipBox(
          key: _tileKeys.putIfAbsent(id, GlobalKey.new),
          generation: generation,
          arriveDelay: FlipBox.stagger(tiles.indexOf(id)),
          child: ActivityTile(
            key: ValueKey(id),
            serverKey: channel.server,
            session: session,
            focused: id == focused,
            small: small,
            onFocus: () => ref.read(focus.notifier).toggle(id),
          ),
        );
      }
      final participant = byUser[id.userId];
      final member = members[id.userId];
      final own = id.userId == self;
      final stream = id.screen && !own
          ? streams.values
                .where(
                  (stream) =>
                      stream.userId == id.userId &&
                      stream.channelId == channel.channel,
                )
                .firstOrNull
          : null;
      final watched = stream != null && watching.contains(stream.key);
      final request = PopoutRequest(
        server: channel.server,
        channel: channel.channel,
        userId: id.userId,
        name: serverData?.authorOf(id.userId).name ?? 'Someone',
        screen: id.screen,
      );
      // Its picture is in a window of its own: none is asked for here.
      final poppedOut = popouts.containsKey(request.windowId);
      final video = poppedOut ? null : videoOf(id);
      if (video != null) {
        wants.add(
          VideoWant(
            trackId: video.trackId,
            width: (size.width * pixels).round(),
            height: (size.height * pixels).round(),
          ),
        );
      }
      final author = serverData?.authorOf(id.userId);
      return FlipBox(
        key: _tileKeys.putIfAbsent(id, GlobalKey.new),
        generation: generation,
        arriveDelay: FlipBox.stagger(tiles.indexOf(id)),
        // A camera or a screen grows as it is: never hidden to be resized.
        resizes: true,
        child: VoiceTileView(
          key: ValueKey(id),
          userId: id.userId,
          name: author?.name ?? 'Someone',
          picture: avatarImage(ref, widget.channel.server, author?.avatarHash),
          screen: id.screen,
          muted:
              participant != null &&
              (participant.muted || participant.serverMuted),
          deafened:
              participant != null &&
              (participant.deafened || participant.serverDeafened),
          serverMuted: participant?.serverMuted ?? false,
          serverDeafened: participant?.serverDeafened ?? false,
          mutedHere: id.screen
              ? watched && streamMutedHere.contains(id.userId)
              : mutedHere.contains(id.userId),
          camera: participant?.camera ?? false,
          paused: id.screen
              ? participant?.screenPaused ?? false
              : participant?.cameraPaused ?? false,
          video: video,
          speaking: speaking.contains(id.userId),
          sound: id.screen ? null : sounds[id.userId],
          focused: id == focused,
          small: small,
          onTap: () => ref.read(focus.notifier).toggle(id),
          onSecondaryTap: voiceTileMenu(
            context: context,
            ref: ref,
            server: channel.server,
            channel: channel.channel,
            userId: id.userId,
            name: author?.name ?? 'Someone',
            screen: id.screen,
            member: member,
            stream: stream,
            watched: watched,
            stoppedWatching: () => ref.read(focus.notifier).clear(),
          ),
          onWatch: stream != null && !watched
              ? () => watchStream(
                  context,
                  ref,
                  stream.key,
                  // Watching opens the stream large (§9.5).
                  opened: () {
                    if (ref.read(focus) != id) {
                      ref.read(focus.notifier).toggle(id);
                    }
                  },
                )
              : null,
          watching: watched,
          onBringBack: poppedOut
              ? () => ref.read(popoutProvider.notifier).close(request.windowId)
              : null,
          viewers: id.screen && own && ownShare != null ? viewers.length : null,
          onViewers: () => _showViewers(context, viewers, serverData),
        ),
      );
    }

    if (tiles.isEmpty && videoOnly) {
      _report(const []);
      return const _NoVideo();
    }
    return LayoutBuilder(
      builder: (context, constraints) {
        wants.clear();
        final layout = _layout(
          constraints.biggest,
          tiles,
          focused,
          tile,
          stripHidden: stripHidden,
          focusedAspect: focusedAspect,
          fullscreen: fullscreen,
        );
        _report(List.of(wants));
        return layout;
      },
    );
  }

  /// Who watches this device's stream (§9.1), by name.
  void _showViewers(
    BuildContext context,
    List<int> viewers,
    ServerData? serverData,
  ) {
    final colors = context.oc;
    showPopover<void>(
      context: context,
      anchor: globalRectOf(context),
      builder: (context) => ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 240, maxHeight: 320),
        child: viewers.isEmpty
            ? Text(
                'No one is watching yet.',
                style: OcText.small.copyWith(color: colors.textSecondary),
              )
            : ListView(
                shrinkWrap: true,
                children: [
                  for (final id in viewers)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: OcSpace.s4),
                      child: Row(
                        children: [
                          MemberAvatar(
                            serverKey: widget.channel.server,
                            userId: id,
                            name: serverData?.authorOf(id).name ?? 'Someone',
                            size: 24,
                          ),
                          const SizedBox(width: OcSpace.s8),
                          Expanded(
                            child: Text(
                              serverData?.authorOf(id).name ?? 'Someone',
                              overflow: TextOverflow.ellipsis,
                              style: OcText.body.copyWith(color: colors.text),
                            ),
                          ),
                        ],
                      ),
                    ),
                ],
              ),
      ),
    );
  }

  Widget _layout(
    Size stage,
    List<VoiceTileId> tiles,
    VoiceTileId? focused,
    Widget Function(VoiceTileId id, Size size, {bool small}) tile, {
    bool stripHidden = false,
    double focusedAspect = wideAspect,
    bool fullscreen = false,
  }) {
    if (focused != null) {
      final others = [
        for (final id in tiles)
          if (id != focused) id,
      ];
      final area = const EdgeInsets.all(focusPadding).deflateSize(stage);
      final activity = focused.session != null;
      // Fullscreen, the picture has the whole screen and the controls and the
      // others lie over it, coming when the pointer is at the bottom edge.
      final overlay = fullscreen;
      final layout = focusLayout(
        area,
        stripHidden || overlay ? 0 : others.length,
      );
      final strip = focusLayout(area, others.length);
      final stripRect = overlay
          ? Rect.fromLTWH(
              0,
              aboveDock(area, focusPadding).height - strip.strip.height,
              area.width,
              strip.strip.height,
            )
          : layout.strip;
      // The button for the others lies at the top middle of their row, over
      // it, and with them gone, just above the dock: it keeps no room of its
      // own.
      final toggleTop = stripHidden
          ? layout.large.bottom -
                VoiceDock.height / 2 -
                tileGap -
                StripToggle.height
          : strip.strip.top + tileGap;
      // A person or a screen goes down to there and the controls lie over it.
      // An activity's page is a native view, which would hide them (the
      // controls cover it while they show), and ends above the row, or, the
      // others hidden, a gap above the button that lies over the dock.
      var room = layout.large;
      if (activity && !overlay && stripHidden) {
        room = Rect.fromLTRB(
          room.left,
          room.top,
          room.right,
          math.max(
            room.top,
            math.min(
              aboveDock(area, focusPadding).height,
              // A gap above the button, which lies just over the dock.
              toggleTop - tileGap,
            ),
          ),
        );
      }
      // A person or a screen keeps its shape. An activity's window has a
      // screen's height and the whole width ("full by 9"): it never grows
      // taller than a screen would.
      final screen = centredTile(room, activity ? wideAspect : focusedAspect);
      final large = !activity
          ? screen
          : overlay
          ? room
          : Rect.fromCenter(
              center: screen.center,
              width: room.width,
              height: screen.height,
            );
      return _group(const Offset(focusPadding, focusPadding) & area, [
        Positioned.fromRect(rect: large, child: tile(focused, large.size)),
        // Along the page's whole bottom, past the stage's edges, and under
        // the button.
        Positioned(
          key: const ValueKey('dock-shade'),
          left: -focusPadding,
          right: -focusPadding,
          bottom: -(VoiceDock.bottomGap + VoiceDock.height / 2),
          height: DockShade.height,
          // The dock lies over a person's or a screen's picture, not an
          // activity's page, which ends above it.
          child: DockShade(shown: overlay || (stripHidden && !activity)),
        ),
        if (others.isNotEmpty && (overlay || !stripHidden))
          Positioned.fromRect(
            key: const ValueKey('strip'),
            rect: stripRect,
            child: _stripOf(
              overlay: overlay,
              children: [
                for (final id in others)
                  SizedBox.fromSize(
                    key: ValueKey(id),
                    size: id.session != null
                        ? stripActivityTile(strip.stripTile)
                        : strip.stripTile,
                    child: tile(
                      id,
                      id.session != null
                          ? stripActivityTile(strip.stripTile)
                          : strip.stripTile,
                      small: true,
                    ),
                  ),
              ],
            ),
          ),
        if (others.isNotEmpty && !overlay)
          Positioned(
            key: const ValueKey('strip-toggle'),
            left: 0,
            right: 0,
            top: toggleTop,
            height: StripToggle.height,
            child: StripToggle(
              hidden: stripHidden,
              onPressed: ref
                  .read(voiceStripHiddenProvider(widget.channel).notifier)
                  .toggle,
            ),
          ),
      ]);
    }
    final area = const EdgeInsets.all(gridPadding).deflateSize(stage);
    final layout = gridLayout(area, tiles.length);
    return _group(layout.group.shift(const Offset(gridPadding, gridPadding)), [
      for (final (index, id) in tiles.indexed)
        Positioned.fromRect(
          key: ValueKey(id),
          rect: layout.tiles[index],
          child: tile(id, layout.tiles[index].size),
        ),
    ]);
  }

  /// The others' row; in fullscreen over an activity it comes with the dock.
  Widget _stripOf({required bool overlay, required List<Widget> children}) {
    final strip = _Strip(children: children);
    return overlay ? DockOverlay(child: strip) : strip;
  }

  /// A tile on its way may be painted outside the group.
  Widget _group(Rect rect, List<Widget> children) => Stack(
    clipBehavior: Clip.none,
    children: [
      Positioned.fromRect(
        rect: rect,
        child: Stack(
          key: ShellKeys.tiles,
          clipBehavior: Clip.none,
          children: children,
        ),
      ),
    ],
  );
}

/// Focus mode's row of the others, centred, scrolling sideways when they don't
/// fit. It clips only sideways: a tile on its way comes from above it.
class _Strip extends StatelessWidget {
  const _Strip({required this.children});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) => ClipRect(
        clipper: const _SidewaysClip(),
        child: SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          clipBehavior: Clip.none,
          child: ConstrainedBox(
            constraints: BoxConstraints(minWidth: constraints.maxWidth),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              spacing: tileGap,
              children: children,
            ),
          ),
        ),
      ),
    );
  }
}

class _SidewaysClip extends CustomClipper<Rect> {
  const _SidewaysClip();

  /// Further than a window is tall.
  static const _reach = 1e5;

  @override
  Rect getClip(Size size) =>
      Rect.fromLTRB(0, -_reach, size.width, size.height + _reach);

  @override
  bool shouldReclip(_SidewaysClip oldClipper) => false;
}

/// Everyone without video hidden, and nobody has any.
class _NoVideo extends ConsumerWidget {
  const _NoVideo();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final colors = context.oc;
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            'No one has video on',
            style: OcText.body.copyWith(color: colors.textSecondary),
          ),
          const SizedBox(height: OcSpace.s12),
          OcButton(
            label: 'Show everyone',
            onPressed: () =>
                ref.read(voiceViewPrefsProvider.notifier).toggleHideNonVideo(),
          ),
        ],
      ),
    );
  }
}

/// Before joining (§4.10): the channel, who is in it, and Join voice.
class _JoinPrompt extends ConsumerStatefulWidget {
  const _JoinPrompt({required this.channel, required this.participants});

  static const _shownAvatars = 8;

  final ChannelRef channel;
  final List<VoiceParticipant> participants;

  @override
  ConsumerState<_JoinPrompt> createState() => _JoinPromptState();
}

class _JoinPromptState extends ConsumerState<_JoinPrompt>
    with TickerProviderStateMixin {
  late final AnimationController _translateController;
  late final AnimationController _opacityController;

  @override
  void initState() {
    super.initState();
    _translateController = AnimationController.unbounded(
      vsync: this,
      value: 6.0,
    );
    _opacityController = AnimationController(vsync: this, value: 0.0);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (MediaQuery.disableAnimationsOf(context)) return;
      _translateController.animateWith(OcSpring.pop.simulation(6.0, 0.0, 0.0));
      _opacityController.animateTo(
        1.0,
        duration: const Duration(milliseconds: 100),
        curve: Curves.easeOut,
      );
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (MediaQuery.disableAnimationsOf(context)) {
      _translateController.value = 0.0;
      _opacityController.value = 1.0;
    }
  }

  @override
  void dispose() {
    _translateController.dispose();
    _opacityController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.oc;
    final channel = widget.channel;
    final participants = widget.participants;
    final data = ref.watch(
      serverProvider(channel.server).select((state) => state.data),
    );
    final name = data?.channels[channel.channel]?.name ?? '';
    final icon = data?.channels[channel.channel]?.icon ?? '';
    final canJoin =
        data?.permissionsIn(channel.channel).has(Permissions.connect) ?? false;
    final extra = participants.length - _JoinPrompt._shownAvatars;

    return AnimatedBuilder(
      animation: Listenable.merge([_translateController, _opacityController]),
      builder: (context, child) => Transform.translate(
        key: const ValueKey('join-prompt-motion'),
        offset: Offset(0, _translateController.value),
        child: Opacity(
          opacity: _opacityController.value.clamp(0.0, 1.0),
          child: child,
        ),
      ),
      child: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(OcSpace.s24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 64,
                height: 64,
                decoration: BoxDecoration(
                  color: colors.selected,
                  borderRadius: BorderRadius.circular(20),
                ),
                child: Center(
                  child: Icon(
                    channelIcon(ChannelKind.voice, icon),
                    size: 20,
                    color: colors.textSecondary,
                  ),
                ),
              ),
              const SizedBox(height: 12),
              Text(
                name,
                textAlign: TextAlign.center,
                style: OcText.title.copyWith(color: colors.text),
              ),
              const SizedBox(height: 6),
              Text(
                participants.isEmpty
                    ? 'No one is here yet.'
                    : '${participants.length} connected',
                style: OcText.body.copyWith(
                  fontSize: 12.5,
                  color: colors.textSecondary,
                ),
              ),
              if (participants.isNotEmpty) ...[
                const SizedBox(height: 16),
                // Overlapping, like a stack of faces.
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    for (final participant in participants.take(
                      _JoinPrompt._shownAvatars,
                    ))
                      Align(
                        widthFactor: 0.8,
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            border: Border.all(color: colors.chat, width: 3),
                          ),
                          child: MemberAvatar(
                            serverKey: channel.server,
                            userId: participant.userId,
                            name:
                                data
                                    ?.members[participant.userId]
                                    ?.displayName ??
                                'Someone',
                            size: 40,
                          ),
                        ),
                      ),
                    if (extra > 0)
                      Container(
                        width: 46,
                        height: 46,
                        alignment: Alignment.center,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: colors.hover,
                          border: Border.all(color: colors.chat, width: 3),
                        ),
                        child: Text(
                          '+$extra',
                          style: OcText.small.copyWith(
                            fontWeight: FontWeight.w600,
                            color: colors.text,
                          ),
                        ),
                      ),
                  ],
                ),
              ],
              const SizedBox(height: 16),
              OcButton.primary(
                label: 'Join voice',
                height: 36,
                padding: const EdgeInsets.symmetric(horizontal: 18),
                onPressed: canJoin
                    ? () => joinVoice(
                        context,
                        ref,
                        channel.server,
                        channel.channel,
                      )
                    : null,
              ),
              if (!canJoin) ...[
                const SizedBox(height: 8),
                Text(
                  "You don't have permission to join this channel.",
                  style: OcText.small.copyWith(color: colors.textMuted),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// Voice on a server that does not have it yet (Phase 1 §9.3).
class _ComingSoon extends ConsumerWidget {
  const _ComingSoon({required this.channel});

  final ChannelRef channel;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final colors = context.oc;
    final name = ref.watch(
      serverProvider(
        channel.server,
      ).select((state) => state.data?.channels[channel.channel]?.name),
    );
    final icon = ref.watch(
      serverProvider(
        channel.server,
      ).select((state) => state.data?.channels[channel.channel]?.icon ?? ''),
    );
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(OcSpace.s24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              channelIcon(ChannelKind.voice, icon),
              size: 40,
              color: colors.textMuted,
            ),
            const SizedBox(height: OcSpace.s12),
            Text(
              name ?? '',
              textAlign: TextAlign.center,
              style: OcText.title.copyWith(color: colors.text),
            ),
            const SizedBox(height: OcSpace.s6),
            Text(
              'Voice chat comes in a later version of Opencord.',
              textAlign: TextAlign.center,
              style: OcText.body.copyWith(color: colors.textSecondary),
            ),
          ],
        ),
      ),
    );
  }
}
