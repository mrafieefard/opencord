import 'package:flutter/material.dart';

import 'package:opencord/core/model/plugins.dart';
import 'package:opencord/ui/theme/oc_colors.dart';
import 'package:opencord/ui/theme/oc_text.dart';

/// `7`, `999`, `1.2K`, `10K`, `1.2M`, like Telegram.
String formatCount(int count) {
  String compact(int value, int unit, String suffix) {
    final whole = value ~/ unit;
    if (whole >= 10) return '$whole$suffix';
    final tenth = (value % unit) * 10 ~/ unit;
    return tenth == 0 ? '$whole$suffix' : '$whole.$tenth$suffix';
  }

  if (count < 1000) return '$count';
  if (count < 1000000) return compact(count, 1000, 'K');
  return compact(count, 1000000, 'M');
}

final _badgeText = OcText.meta.copyWith(
  fontSize: 11,
  fontWeight: FontWeight.w600,
  height: 1,
);

/// How many are in a voice channel and how many it takes: a pill split by a
/// slanted edge, the count on the left and the limit on the raised right.
class LimitBadge extends StatelessWidget {
  const LimitBadge({super.key, required this.count, required this.limit});

  final int count;
  final int limit;

  static const double height = 18;

  @override
  Widget build(BuildContext context) {
    final colors = context.oc;
    Widget number(int value, Color color) => Center(
      widthFactor: 1,
      child: Text('$value', style: _badgeText.copyWith(color: color)),
    );
    return ClipRRect(
      borderRadius: BorderRadius.circular(height / 2),
      // Tints of the text colour, so both halves read on any row.
      child: ColoredBox(
        color: colors.text.withValues(alpha: 0.06),
        child: SizedBox(
          height: height,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.only(left: 7, right: 2),
                child: number(count, colors.textSecondary),
              ),
              ClipPath(
                clipper: const _SlashClipper(),
                child: ColoredBox(
                  color: colors.text.withValues(alpha: 0.12),
                  child: Padding(
                    padding: const EdgeInsets.only(
                      left: _SlashClipper.slant + 3,
                      right: 7,
                    ),
                    child: number(limit, colors.textMuted),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Cuts the left edge as a `/`.
class _SlashClipper extends CustomClipper<Path> {
  const _SlashClipper();

  static const double slant = 6;

  @override
  Path getClip(Size size) => Path()
    ..moveTo(slant, 0)
    ..lineTo(size.width, 0)
    ..lineTo(size.width, size.height)
    ..lineTo(0, size.height)
    ..close();

  @override
  bool shouldReclip(_SlashClipper oldClipper) => false;
}

/// Unread count: an inverted pill, or a grey one when muted (§5.3).
class UnreadBadge extends StatelessWidget {
  const UnreadBadge({
    super.key,
    required this.count,
    this.muted = false,
    this.inverted = false,
  });

  final int count;
  final bool muted;
  final bool inverted;

  @override
  Widget build(BuildContext context) {
    final colors = context.oc;
    final color = inverted
        ? colors.onAccent
        : (muted ? colors.selected : colors.accent);
    final textColor = inverted
        ? colors.accent
        : (muted ? colors.textSecondary : colors.onAccent);
    return Container(
      constraints: const BoxConstraints(minWidth: 18),
      height: 18,
      padding: const EdgeInsets.symmetric(horizontal: 5),
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: color,
        borderRadius: BorderRadius.circular(9),
      ),
      child: Text(
        formatCount(count),
        style: _badgeText.copyWith(color: textColor),
      ),
    );
  }
}

/// An inverted LIVE pill for screen sharing (§5.3); PAUSED, quiet, while
/// the stream is paused (voice tabs spec §3.9).
class LivePill extends StatelessWidget {
  const LivePill({super.key, this.paused = false});

  final bool paused;

  @override
  Widget build(BuildContext context) {
    final colors = context.oc;
    return Container(
      // No alignment: it would stretch the pill to the height of its row.
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
      decoration: BoxDecoration(
        color: paused ? colors.selected : colors.accent,
        borderRadius: BorderRadius.circular(5),
      ),
      child: Text(
        paused ? 'PAUSED' : 'LIVE',
        style: _badgeText.copyWith(
          color: paused ? colors.textMuted : colors.onAccent,
          fontSize: 10.5,
          fontWeight: FontWeight.w700,
          letterSpacing: 0.4,
        ),
      ),
    );
  }
}

/// Connection state of a server: a filled dot when connected, a hollow one
/// while connecting (§5.3).
class ConnectionDot extends StatelessWidget {
  const ConnectionDot({super.key, required this.connected, this.size = 8});

  final bool connected;
  final double size;

  @override
  Widget build(BuildContext context) {
    final colors = context.oc;
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: connected ? colors.text : null,
        border: connected
            ? null
            : Border.all(color: colors.textSecondary, width: 1.5),
      ),
    );
  }
}

/// A label identifying a bot or plugin author: the app's existing small label style.
class PluginBadge extends StatelessWidget {
  const PluginBadge({super.key});

  @override
  Widget build(BuildContext context) {
    final colors = context.oc;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
      decoration: BoxDecoration(
        color: colors.hover,
        borderRadius: BorderRadius.circular(4),
        border: Border.all(color: colors.border),
      ),
      child: Text(
        'Plugin',
        maxLines: 1,
        style: OcText.meta.copyWith(
          color: colors.textSecondary,
          fontSize: 10.5,
          fontWeight: FontWeight.w600,
          letterSpacing: 0.2,
        ),
      ),
    );
  }
}

/// A badge for a plugin's signature state: Signed, Verified, Unsigned, Dev.
class PluginSignatureBadge extends StatelessWidget {
  const PluginSignatureBadge({
    super.key,
    required this.signature,
    this.githubCheck = GithubCheck.unspecified,
  });

  final PluginSignature signature;
  final GithubCheck githubCheck;

  String get label {
    if (signature == PluginSignature.dev) return 'Dev';
    if (githubCheck == GithubCheck.verified) return 'Verified';
    if (signature == PluginSignature.signed) return 'Signed';
    return 'Unsigned';
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.oc;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1.5),
      decoration: BoxDecoration(
        color: colors.hover,
        borderRadius: BorderRadius.circular(4),
        border: Border.all(color: colors.border),
      ),
      child: Text(
        label,
        maxLines: 1,
        style: OcText.meta.copyWith(
          color: colors.textSecondary,
          fontSize: 10.5,
          fontWeight: FontWeight.w600,
          letterSpacing: 0.2,
        ),
      ),
    );
  }
}

/// A badge for a plugin's execution state: Running, Stopped, Crashed, Starting.
class PluginStatusBadge extends StatelessWidget {
  const PluginStatusBadge({super.key, required this.state});

  final PluginState state;

  String get label => switch (state) {
    PluginState.running => 'Running',
    PluginState.stopped => 'Stopped',
    PluginState.crashed => 'Crashed',
    PluginState.starting => 'Starting',
  };

  @override
  Widget build(BuildContext context) {
    final colors = context.oc;
    final isRunning = state == PluginState.running;
    final isCrashed = state == PluginState.crashed;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1.5),
      decoration: BoxDecoration(
        color: isRunning ? colors.selected : colors.hover,
        borderRadius: BorderRadius.circular(4),
        border: Border.all(color: colors.border),
      ),
      child: Text(
        label,
        maxLines: 1,
        style: OcText.meta.copyWith(
          color: isCrashed ? colors.text : colors.textSecondary,
          fontSize: 10.5,
          fontWeight: FontWeight.w600,
          letterSpacing: 0.2,
        ),
      ),
    );
  }
}

/// A small pill marking newly requested permissions in an update review.
class NewBadge extends StatelessWidget {
  const NewBadge({super.key});

  @override
  Widget build(BuildContext context) {
    final colors = context.oc;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
      decoration: BoxDecoration(
        color: colors.accent,
        borderRadius: BorderRadius.circular(4),
      ),
      child: Text(
        'New',
        maxLines: 1,
        style: OcText.meta.copyWith(
          color: colors.onAccent,
          fontSize: 10,
          fontWeight: FontWeight.w700,
          letterSpacing: 0.3,
        ),
      ),
    );
  }
}
