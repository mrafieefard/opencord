import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import 'package:opencord/core/hotkeys.dart';
import 'package:opencord/core/model/voice.dart';
import 'package:opencord/ui/widgets/key_hint.dart';

/// Steps through text channels (Alt+↑/↓).
class ChannelStepIntent extends Intent {
  const ChannelStepIntent(this.delta);

  final int delta;
}

/// Steps through unread channels (Alt+Shift+↑/↓).
class UnreadStepIntent extends Intent {
  const UnreadStepIntent(this.delta);

  final int delta;
}

/// Steps through servers (Ctrl+Alt+↑/↓).
class ServerStepIntent extends Intent {
  const ServerStepIntent(this.delta);

  final int delta;
}

class ToggleMuteIntent extends Intent {
  const ToggleMuteIntent();
}

class ToggleDeafenIntent extends Intent {
  const ToggleDeafenIntent();
}

class ToggleMembersIntent extends Intent {
  const ToggleMembersIntent();
}

/// Opens the soundboard while in voice (Phase 2 plan §11.7).
class OpenSoundboardIntent extends Intent {
  const OpenSoundboardIntent();
}

/// Escape with nothing else to close: leaves voice focus mode, or marks
/// the open channel read.
class MarkReadIntent extends Intent {
  const MarkReadIntent();
}

class QuickSwitcherIntent extends Intent {
  const QuickSwitcherIntent();
}

class UserSettingsIntent extends Intent {
  const UserSettingsIntent();
}

class FullscreenIntent extends Intent {
  const FullscreenIntent();
}

class BackIntent extends Intent {
  const BackIntent();
}

class ForwardIntent extends Intent {
  const ForwardIntent();
}

/// Opens a tab (voice tabs §3.10).
class NewTabIntent extends Intent {
  const NewTabIntent();
}

/// Closes the front tab; with one tab, nothing.
class CloseTabIntent extends Intent {
  const CloseTabIntent();
}

/// Brings back the last closed tab.
class ReopenTabIntent extends Intent {
  const ReopenTabIntent();
}

class NextTabIntent extends Intent {
  const NextTabIntent();
}

class PreviousTabIntent extends Intent {
  const PreviousTabIntent();
}

/// The tab at [index] (0–7); 8 is the last tab.
class TabAtIntent extends Intent {
  const TabAtIntent(this.index);

  final int index;
}

/// Ctrl+Shift+F12 in debug builds (plan §11).
class DebugMenuIntent extends Intent {
  const DebugMenuIntent();
}

/// The app-wide shortcuts of §7. Ctrl becomes ⌘ on macOS; Alt stays ⌥.
Map<ShortcutActivator, Intent> shellShortcuts(TargetPlatform platform) {
  SingleActivator primary(
    LogicalKeyboardKey key, {
    bool shift = false,
    bool alt = false,
  }) => appShortcut(key, platform, shift: shift, alt: alt);
  final mac = platform == TargetPlatform.macOS;
  return {
    primary(LogicalKeyboardKey.keyK): const QuickSwitcherIntent(),
    primary(LogicalKeyboardKey.comma): const UserSettingsIntent(),
    const SingleActivator(LogicalKeyboardKey.arrowUp, alt: true):
        const ChannelStepIntent(-1),
    const SingleActivator(LogicalKeyboardKey.arrowDown, alt: true):
        const ChannelStepIntent(1),
    const SingleActivator(LogicalKeyboardKey.arrowUp, alt: true, shift: true):
        const UnreadStepIntent(-1),
    const SingleActivator(LogicalKeyboardKey.arrowDown, alt: true, shift: true):
        const UnreadStepIntent(1),
    primary(LogicalKeyboardKey.arrowUp, alt: true): const ServerStepIntent(-1),
    primary(LogicalKeyboardKey.arrowDown, alt: true): const ServerStepIntent(1),
    primary(LogicalKeyboardKey.keyM, shift: true): const ToggleMuteIntent(),
    primary(LogicalKeyboardKey.keyD, shift: true): const ToggleDeafenIntent(),
    primary(LogicalKeyboardKey.keyU, shift: true): const ToggleMembersIntent(),
    primary(LogicalKeyboardKey.keyB, shift: true): const OpenSoundboardIntent(),
    const SingleActivator(LogicalKeyboardKey.escape): const MarkReadIntent(),
    const SingleActivator(LogicalKeyboardKey.arrowLeft, alt: true):
        const BackIntent(),
    const SingleActivator(LogicalKeyboardKey.arrowRight, alt: true):
        const ForwardIntent(),
    if (mac) ...{
      const SingleActivator(LogicalKeyboardKey.bracketLeft, meta: true):
          const BackIntent(),
      const SingleActivator(LogicalKeyboardKey.bracketRight, meta: true):
          const ForwardIntent(),
      const SingleActivator(LogicalKeyboardKey.keyF, control: true, meta: true):
          const FullscreenIntent(),
    } else
      const SingleActivator(LogicalKeyboardKey.f11): const FullscreenIntent(),
    if (kDebugMode)
      primary(LogicalKeyboardKey.f12, shift: true): const DebugMenuIntent(),
    ...tabShortcuts(platform),
  };
}

/// Chrome's tab keys, and Safari's on macOS (voice tabs §3.10). On macOS
/// the menu bar's Window menu owns ⌘T, ⇧⌘T, ⌘W, ⇧⌘[ and ⇧⌘], so they
/// aren't bound here too.
Map<ShortcutActivator, Intent> tabShortcuts(TargetPlatform platform) {
  final mac = platform == TargetPlatform.macOS;
  SingleActivator primary(LogicalKeyboardKey key, {bool shift = false}) =>
      appShortcut(key, platform, shift: shift);
  const digits = [
    LogicalKeyboardKey.digit1,
    LogicalKeyboardKey.digit2,
    LogicalKeyboardKey.digit3,
    LogicalKeyboardKey.digit4,
    LogicalKeyboardKey.digit5,
    LogicalKeyboardKey.digit6,
    LogicalKeyboardKey.digit7,
    LogicalKeyboardKey.digit8,
    LogicalKeyboardKey.digit9,
  ];
  return {
    const SingleActivator(LogicalKeyboardKey.tab, control: true):
        const NextTabIntent(),
    const SingleActivator(LogicalKeyboardKey.tab, control: true, shift: true):
        const PreviousTabIntent(),
    for (final (index, digit) in digits.indexed)
      primary(digit): TabAtIntent(index),
    if (mac) ...{
      const SingleActivator(
        LogicalKeyboardKey.arrowRight,
        alt: true,
        meta: true,
      ): const NextTabIntent(),
      const SingleActivator(
        LogicalKeyboardKey.arrowLeft,
        alt: true,
        meta: true,
      ): const PreviousTabIntent(),
    } else ...{
      primary(LogicalKeyboardKey.keyT): const NewTabIntent(),
      primary(LogicalKeyboardKey.keyW): const CloseTabIntent(),
      primary(LogicalKeyboardKey.keyT, shift: true): const ReopenTabIntent(),
      const SingleActivator(LogicalKeyboardKey.pageDown, control: true):
          const NextTabIntent(),
      const SingleActivator(LogicalKeyboardKey.pageUp, control: true):
          const PreviousTabIntent(),
    },
  };
}

/// [shortcuts] without the ones a keybind uses: keybinds come first, and
/// a toggle on both would flip twice.
Map<ShortcutActivator, Intent> leavingKeybinds(
  Map<ShortcutActivator, Intent> shortcuts,
  List<HotkeyBinding> keybinds,
) {
  final taken = {
    for (final keybind in keybinds) ?Accelerator.parse(keybind.keys),
  };
  bool usedByKeybind(ShortcutActivator activator) =>
      activator is SingleActivator &&
      taken.contains(
        Accelerator(
          key: activator.trigger,
          ctrl: activator.control,
          alt: activator.alt,
          shift: activator.shift,
          logo: activator.meta,
        ),
      );
  return {
    for (final MapEntry(:key, :value) in shortcuts.entries)
      if (!usedByKeybind(key)) key: value,
  };
}
