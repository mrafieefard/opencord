import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:opencord/core/providers/providers.dart';
import 'package:opencord/core/providers/voice_reconnect.dart';
import 'package:opencord/core/repository/repository.dart';
import 'package:opencord/ui/motion/oc_spring.dart';
import 'package:opencord/ui/theme/oc_colors.dart';
import 'package:opencord/ui/theme/oc_icons.dart';
import 'package:opencord/ui/theme/oc_metrics.dart';
import 'package:opencord/ui/theme/oc_text.dart';
import 'package:opencord/ui/widgets/ellipsis_text.dart';
import 'package:opencord/ui/widgets/oc_button.dart';
import 'package:opencord/ui/widgets/oc_float.dart';
import 'package:opencord/ui/widgets/oc_icon_button.dart';
import 'package:opencord/ui/widgets/toast.dart';

/// A float under the title row while this device is out of a call it didn't
/// leave, as Discord's (D88): what happened, to which call, and a button to
/// get back in.
///
/// One line in a float like the columns under it: margins 0 8 8, the title
/// row's height. Appears and leaves by height on pane / paneOut (§5.19).
class VoiceReconnectBar extends ConsumerStatefulWidget {
  const VoiceReconnectBar({super.key});

  static const barKey = Key('voice-reconnect-bar');
  static const height = OcFloats.titleBar;

  @override
  ConsumerState<VoiceReconnectBar> createState() => _VoiceReconnectBarState();
}

class _VoiceReconnectBarState extends ConsumerState<VoiceReconnectBar>
    with SingleTickerProviderStateMixin {
  bool _busy = false;
  late final AnimationController _controller;
  VoiceDrop? _lastDrop;

  /// The channel's and the server's name.
  (String, String)? _lastPlace;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController.unbounded(vsync: this, value: 0.0);
    _controller.addListener(() {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _reconnect() async {
    setState(() => _busy = true);
    try {
      await ref.read(voiceReconnectProvider.notifier).reconnect();
    } on RepoException catch (error) {
      if (mounted) showOcToast(context, error.message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _syncAnimation(bool shown) {
    final disableAnimations = MediaQuery.disableAnimationsOf(context);
    if (disableAnimations) {
      _controller.value = shown ? 1.0 : 0.0;
      return;
    }
    final target = shown ? 1.0 : 0.0;
    if ((_controller.value - target).abs() < 0.001) return;
    if (shown) {
      _controller.animateWith(
        OcSpring.pane.simulation(_controller.value, 1.0, _controller.velocity),
      );
    } else {
      _controller.animateWith(
        OcSpring.paneOut.simulation(
          _controller.value,
          0.0,
          _controller.velocity,
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final drop = ref.watch(voiceReconnectProvider);
    final (channel, server) = drop == null
        ? (null, null)
        : ref.watch(
            serverProvider(drop.serverKey).select(
              (state) => (
                state.data?.channels[drop.channelId]?.name,
                state.data?.info.name,
              ),
            ),
          );

    final shown = drop != null && channel != null;
    if (shown) {
      _lastDrop = drop;
      _lastPlace = (channel, server ?? '');
    }

    _syncAnimation(shown);

    final progress = _controller.value.clamp(0.0, 1.0);
    if (progress <= 0.001 && !shown) return const SizedBox.shrink();

    // While it leaves, it keeps saying what it said.
    final activeDrop = drop ?? _lastDrop;
    final place = shown ? (channel, server ?? '') : _lastPlace;
    if (activeDrop == null || place == null) return const SizedBox.shrink();

    return ClipRect(
      child: Align(
        alignment: Alignment.topCenter,
        heightFactor: progress,
        child: Padding(
          padding: const EdgeInsets.only(
            left: OcFloats.gap,
            right: OcFloats.gap,
            bottom: OcFloats.gap,
          ),
          child: OcFloat(
            key: VoiceReconnectBar.barKey,
            child: _content(activeDrop, place.$1, place.$2),
          ),
        ),
      ),
    );
  }

  Widget _content(VoiceDrop drop, String channel, String server) {
    final colors = context.oc;
    final title = switch (drop.reason) {
      VoiceDropReason.closed => 'Your call ended when Opencord closed',
      VoiceDropReason.elsewhere => 'Your call moved to another device',
      VoiceDropReason.refused => "Couldn't get back into your call",
    };
    // A refusal's own reason says more than the server's name.
    final why = drop.message ?? '';
    final detail = [
      channel,
      if (drop.reason == VoiceDropReason.refused && why.isNotEmpty)
        why
      else if (server.isNotEmpty)
        server,
    ].join(' · ');

    return ConstrainedBox(
      // The float's border is outside it.
      constraints: const BoxConstraints(
        minHeight: VoiceReconnectBar.height - 2,
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: OcSpace.s6,
          // Leaves the float's 40 px around the 28 px buttons.
          vertical: 5,
        ),
        // What happened and the way back, in the middle of the window; the
        // room left of them matches the close button's.
        child: Row(
          children: [
            const SizedBox(width: OcSize.hitCompact),
            Expanded(
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Flexible(
                    child: EllipsisText(
                      title,
                      style: OcText.body.copyWith(
                        color: colors.text,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  const SizedBox(width: OcSpace.s8),
                  Flexible(
                    child: EllipsisText(
                      detail,
                      style: OcText.body.copyWith(color: colors.textMuted),
                    ),
                  ),
                  const SizedBox(width: OcSpace.s16),
                  OcButton.primary(
                    label: 'Reconnect',
                    dense: true,
                    busy: _busy,
                    onPressed: _busy ? null : _reconnect,
                  ),
                ],
              ),
            ),
            OcIconButton(
              icon: OcIcons.close,
              tooltip: 'Dismiss',
              size: OcIconButtonSize.compact,
              onPressed: ref.read(voiceReconnectProvider.notifier).dismiss,
            ),
          ],
        ),
      ),
    );
  }
}
