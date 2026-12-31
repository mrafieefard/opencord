import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:opencord/features/updates/restart_handoff.dart';
import 'package:opencord/features/updates/update_restart.dart';
import 'package:opencord/features/updates/update_service.dart';
import 'package:opencord/features/tabs/tab_layout.dart';
import 'package:opencord/ui/theme/oc_colors.dart';
import 'package:opencord/ui/theme/oc_icons.dart';
import 'package:opencord/ui/theme/oc_motion.dart';
import 'package:opencord/ui/theme/oc_update_colors.dart';
import 'package:opencord/ui/widgets/hoverable.dart';
import 'package:opencord/ui/widgets/state_icon.dart';

/// Whether the title row keeps room for [UpdateButton]: while an update
/// waits, and while the restart's cover holds it.
bool updateButtonShown(WidgetRef ref) =>
    ref.watch(updateReadyProvider) != null ||
    ref.watch(updateSquareHeldProvider);

/// The update button in the title row, after the `+`: a green icon, shown
/// while an update waits, never dismissed. Clicking it restarts on the update through the
/// launcher; the cover's square leaves from it and comes home to it.
class UpdateButton extends ConsumerStatefulWidget {
  const UpdateButton({super.key});

  /// The button, while it shows.
  static const key_ = Key('update-button');

  @override
  ConsumerState<UpdateButton> createState() => _UpdateButtonState();
}

class _UpdateButtonState extends ConsumerState<UpdateButton> {
  /// The version shown, kept while the button fades away.
  String? _version;

  Future<void> _activate(String version) async {
    final handoff = ref.read(restartHandoffProvider);
    await restartForUpdate(context, () => handoff.restart(to: version));
  }

  @override
  Widget build(BuildContext context) {
    final ready = ref.watch(updateReadyProvider);
    final held = ref.watch(updateSquareHeldProvider);
    if (ready != null) _version = ready;
    final version = _version;
    final motion = OcMotion.of(context);
    final colors = context.oc;
    // Held: the cover's own square stands in for it, and it keeps its place
    // for that square to come home to.
    final visible = ready != null && !held;
    return IgnorePointer(
      ignoring: !visible,
      child: AnimatedOpacity(
        opacity: visible ? 1 : 0,
        duration: motion.morph,
        child: AnimatedScale(
          scale: visible ? 1 : 0.8,
          duration: motion.morph,
          curve: Curves.easeOutBack,
          child: SizedBox.square(
            key: ref.read(updateSquareHomeKeyProvider),
            dimension: plusWidth,
            child: Tooltip(
              message: 'Restart to update to ${version ?? ''}',
              excludeFromSemantics: true,
              child: Hoverable(
                key: UpdateButton.key_,
                onTap: version == null
                    ? null
                    : () => unawaited(_activate(version)),
                semanticLabel:
                    'Update ready. Restart to update to '
                    '${version ?? ''}.',
                focusRadius: BorderRadius.circular(8),
                builder: (context, state) => AnimatedContainer(
                  duration: motion.hover,
                  decoration: BoxDecoration(
                    color: state.pressed
                        ? colors.selected
                        : state.hovered
                        ? colors.hover
                        : null,
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Center(
                    child: StateIcon(
                      OcIcons.download,
                      size: 16,
                      color: UpdateColors.button,
                      hovered: state.hovered,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
