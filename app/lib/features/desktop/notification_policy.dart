import 'package:opencord/core/model/message.dart';
import 'package:opencord/core/repository/repository.dart';
import 'package:opencord/core/settings/app_settings.dart';
import 'package:opencord/core/settings/local_prefs.dart';

/// Whether a new message notifies, and as what.
enum NotifyAs { none, message, mention }

typedef PresenceStatus = SelfPresence;

/// What a new message does on the desktop (§8.1 Notifications, §15):
/// nothing while the window is focused, in do not disturb or with
/// notifications off, or at the "nothing" level; at "only mentions", just
/// what mentions the user.
NotifyAs notifyAs({
  required Message message,
  required int selfId,
  required AppSettings settings,
  required NotifyLevel level,
  required bool mentioned,
  required bool windowFocused,
  required SelfPresence presence,
}) {
  if (!settings.desktopNotifications ||
      windowFocused ||
      presence == SelfPresence.doNotDisturb ||
      message.authorId == selfId ||
      message.isSystem ||
      level == NotifyLevel.none) {
    return NotifyAs.none;
  }
  if (mentioned) return NotifyAs.mention;
  if (level == NotifyLevel.mentions) return NotifyAs.none;
  return NotifyAs.message;
}

/// Whether a new message asks for the user's attention (§15): the window
/// urgency hint on Linux, a taskbar flash on Windows, a Dock bounce on
/// macOS. Only mentions, while the window is away, with "flash taskbar"
/// on, not in do not disturb and not at the "nothing" level.
bool wantsAttention({
  required Message message,
  required int selfId,
  required AppSettings settings,
  required NotifyLevel level,
  required bool mentioned,
  required bool windowFocused,
  required SelfPresence presence,
}) =>
    settings.flashTaskbar &&
    level != NotifyLevel.none &&
    !windowFocused &&
    presence != SelfPresence.doNotDisturb &&
    message.authorId != selfId &&
    !message.isSystem &&
    mentioned;

/// What an incoming private message or friend request does on the desktop (§15):
/// nothing while notifications are disabled, in do not disturb, or while
/// the conversation is open in the focused window.
NotifyAs notifyPrivate({
  required AppSettings settings,
  required bool windowFocused,
  required bool chatOpen,
  required SelfPresence presence,
}) {
  if (!settings.desktopNotifications ||
      (windowFocused && chatOpen) ||
      presence == SelfPresence.doNotDisturb) {
    return NotifyAs.none;
  }
  return NotifyAs.message;
}

/// Whether a private message asks for the user's attention (§15):
/// taskbar flash or dock bounce while the window is away and not in do not
/// disturb.
bool wantsPrivateAttention({
  required AppSettings settings,
  required bool windowFocused,
  required SelfPresence presence,
}) =>
    settings.flashTaskbar &&
    !windowFocused &&
    presence != SelfPresence.doNotDisturb;
