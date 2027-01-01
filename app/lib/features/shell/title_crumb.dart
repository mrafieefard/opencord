import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:opencord/core/providers/providers.dart';
import 'package:opencord/features/home/friend_rows.dart';
import 'package:opencord/features/home/friends_page.dart';
import 'package:opencord/features/members/member_avatar.dart';
import 'package:opencord/features/shell/navigation.dart';
import 'package:opencord/features/shell/shell_keys.dart';
import 'package:opencord/ui/theme/oc_colors.dart';
import 'package:opencord/ui/theme/oc_icons.dart';
import 'package:opencord/ui/theme/oc_text.dart';
import 'package:opencord/ui/widgets/channel_glyph.dart';

/// What sits in an avatar's place on the crumb or a tab.
enum FaceAvatar { server, home, contact }

/// What the crumb, or a tab, shows (voice tabs §3.1, §3.3): an avatar, the
/// server's (or home's) name and a slash on the crumb only, a glyph, and a
/// name. [key] tells faces apart, for the cross-fade between them.
@immutable
class TabFace {
  const TabFace({
    required this.key,
    required this.avatar,
    this.serverKey = '',
    this.peer,
    required this.mid,
    this.glyph,
    this.glyphPeer,
    required this.name,
  });

  final String key;
  final FaceAvatar avatar;

  /// The server, for [FaceAvatar.server].
  final String serverKey;

  /// The contact, for [FaceAvatar.contact].
  final String? peer;

  /// The server's name (or `Private messages`), before the slash.
  final String mid;

  /// The glyph before the name; a contact's avatar there instead when
  /// [glyphPeer] is set; neither for a conversation's tab.
  final IconData? glyph;
  final String? glyphPeer;
  final String name;

  @override
  bool operator ==(Object other) =>
      other is TabFace &&
      other.key == key &&
      other.mid == mid &&
      other.name == name &&
      other.glyph == glyph;

  @override
  int get hashCode => Object.hash(key, mid, name, glyph);
}

/// The crumb's face: the open server and channel, or home and the open
/// conversation or friends page. Null with nothing to show.
TabFace? watchCrumbFace(WidgetRef ref) {
  final homeShown = ref.watch(homeShownProvider);
  final servers = ref.watch(serverListProvider);
  final contacts = ref.watch(privateContactsProvider);
  if (servers.isEmpty && contacts.all.isEmpty) return null;
  if (homeShown) {
    final peer = ref.watch(currentPeerProvider);
    if (peer != null) {
      return TabFace(
        key: 'crumb|peer|$peer',
        avatar: FaceAvatar.home,
        mid: 'Private messages',
        glyphPeer: peer,
        name: ref.watch(contactNameProvider(peer)),
      );
    }
    final requests = ref.watch(friendsTabProvider) == FriendsTab.requests;
    return TabFace(
      key: 'crumb|friends|$requests',
      avatar: FaceAvatar.home,
      mid: 'Private messages',
      glyph: requests ? OcIcons.mail : OcIcons.group,
      name: requests ? 'Message requests' : 'Friends',
    );
  }
  final serverKey = ref.watch(currentServerProvider);
  final serverName = serverKey == null
      ? ''
      : ref.watch(serverProvider(serverKey)).data?.info.name ??
            servers.where((s) => s.key == serverKey).firstOrNull?.name ??
            '';
  final channelId = ref.watch(currentChannelProvider);
  final channel = (serverKey != null && channelId != null)
      ? ref.watch(serverProvider(serverKey)).data?.channels[channelId]
      : null;
  return TabFace(
    key: 'crumb|$serverKey|${channel?.id}',
    avatar: FaceAvatar.server,
    serverKey: serverKey ?? '',
    mid: serverName,
    glyph: channel == null
        ? OcIcons.tag
        : channelIcon(channel.kind, channel.icon),
    name: channel?.name.replaceFirst(RegExp(r'^#'), '') ?? '',
  );
}

/// A face's avatar at [size]: the server's, home's square, or a contact's.
Widget faceAvatar(
  BuildContext context,
  TabFace face, {
  double size = 20,
  Color? background,
}) {
  final colors = context.oc;
  return switch (face.avatar) {
    FaceAvatar.server => ServerAvatar(
      serverKey: face.serverKey,
      name: face.mid,
      size: size,
      borderRadius: 6,
      backgroundColor: background ?? colors.selected,
      initialsStyle: OcText.bodyStrong.copyWith(
        fontSize: 8.5,
        fontWeight: FontWeight.w700,
        color: colors.text,
        height: 1,
      ),
    ),
    FaceAvatar.home => Container(
      width: size,
      height: size,
      alignment: Alignment.center,
      decoration: ShapeDecoration(
        color: background ?? colors.selected,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(6)),
      ),
      child: Icon(OcIcons.chat, size: 13, color: colors.text),
    ),
    FaceAvatar.contact => ContactAvatar(
      peer: face.peer ?? '',
      size: size,
      presenceDot: false,
    ),
  };
}

class TitleCrumb extends ConsumerWidget {
  const TitleCrumb({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final colors = context.oc;
    final face = watchCrumbFace(ref);
    if (face == null) return const SizedBox.shrink();
    final leftIcon = faceAvatar(context, face);
    final leftName = face.mid;
    final rightName = face.name;
    final rightIcon = face.glyphPeer != null
        ? ContactAvatar(peer: face.glyphPeer!, size: 20, presenceDot: false)
        : Icon(face.glyph, size: 16, color: colors.textSecondary);

    return Row(
      key: ShellKeys.crumb,
      mainAxisSize: MainAxisSize.min,
      children: [
        leftIcon,
        const SizedBox(width: 7),
        Flexible(
          child: Text(
            leftName,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: OcText.body.copyWith(
              fontSize: 13,
              fontWeight: FontWeight.w500,
              color: colors.textSecondary,
              height: 1.25,
            ),
          ),
        ),
        const SizedBox(width: 7),
        Text(
          '/',
          style: OcText.body.copyWith(
            fontSize: 13,
            color: colors.textMuted,
            height: 1.25,
          ),
        ),
        const SizedBox(width: 7),
        rightIcon,
        const SizedBox(width: 7),
        Flexible(
          child: Text(
            rightName,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: OcText.bodyStrong.copyWith(
              fontSize: 13,
              fontWeight: FontWeight.w600,
              color: colors.text,
              height: 1.25,
            ),
          ),
        ),
      ],
    );
  }
}
