import 'package:opencord/core/model/channel.dart';
import 'package:opencord/core/model/commands.dart';
import 'package:opencord/core/model/permissions.dart';
import 'package:opencord/core/model/user.dart';
import 'package:opencord/core/providers/channel_audience.dart';
import 'package:opencord/core/providers/mention_rules.dart';
import 'package:opencord/core/providers/server_state.dart';
import 'package:opencord/features/chat/mentions.dart';
import 'package:opencord/ui/emoji/emoji.dart';

/// One line of the composer's autocomplete (§4.6).
sealed class Suggestion {
  const Suggestion();

  /// What replaces the typed token.
  String get insert;
}

final class MemberSuggestion extends Suggestion {
  const MemberSuggestion(this.member, {this.role});

  final Member member;
  final String? role;

  @override
  String get insert => '@${member.displayName} ';
}

/// Everyone who can see the channel.
final class EveryoneSuggestion extends Suggestion {
  const EveryoneSuggestion();

  @override
  String get insert => '@everyone ';
}

final class RoleSuggestion extends Suggestion {
  const RoleSuggestion(this.role);

  final Role role;

  @override
  String get insert => '@${role.name} ';
}

final class ChannelSuggestion extends Suggestion {
  const ChannelSuggestion(this.channel);

  final Channel channel;

  @override
  String get insert => '#${channel.name} ';
}

final class EmojiSuggestion extends Suggestion {
  const EmojiSuggestion(this.emoji, {this.tone = 0});

  final Emoji emoji;

  /// The chosen skin tone.
  final int tone;

  String get char => emoji.toned(tone);

  @override
  String get insert => '$char ';
}

/// A chat command (Phase 3 §19.6); dimmed with [unavailable] when it
/// can't be used here now.
final class CommandSuggestion extends Suggestion {
  const CommandSuggestion(this.spec, {this.unavailable});

  final CommandSpec spec;
  final String? unavailable;

  @override
  String get insert => '/${spec.name} ';
}

/// A value suggested for a command's option.
final class ChoiceSuggestion extends Suggestion {
  const ChoiceSuggestion(this.choice);

  final CommandChoice choice;

  @override
  String get insert => choice.name;
}

const maxSuggestions = 8;

/// 0 when [name] starts with [query], 1 when one of its words does.
int? _rank(String name, String query) {
  final lower = name.toLowerCase();
  if (lower.startsWith(query)) return 0;
  if (lower.split(RegExp(r'[\s\-_]')).any((word) => word.startsWith(query))) {
    return 1;
  }
  return null;
}

List<T> _best<T>(
  Iterable<T> items,
  String Function(T item) name,
  String query,
) {
  final ranked = [
    for (final item in items)
      if (_rank(name(item), query) case final rank?) (rank, item),
  ];
  ranked.sort((a, b) {
    if (a.$1 != b.$1) return a.$1 - b.$1;
    return name(a.$2).toLowerCase().compareTo(name(b.$2).toLowerCase());
  });
  return [for (final (_, item) in ranked.take(maxSuggestions)) item];
}

/// Suggestions for [token] in [channel]: members who can see the channel,
/// channels the reader can see, or emoji.
List<Suggestion> suggest(
  ServerData data,
  Channel channel,
  ActiveToken token, {
  int skinTone = 0,
}) {
  final query = token.query.toLowerCase();
  switch (token.trigger) {
    case '@':
      // @everyone and roles keep a few places even when members fill the list.
      final others = <Suggestion>[
        if (data.permissionsIn(channel.id).has(Permissions.mentionEveryone) &&
            'everyone'.startsWith(query))
          const EveryoneSuggestion(),
        for (final role in _best(
          [
            for (final id in mentionableRoles(data, channel.id).keys)
              data.roles[id]!,
          ],
          (role) => role.name,
          query,
        ))
          RoleSuggestion(role),
      ].take(maxSuggestions ~/ 2).toList();
      return [
        for (final member in _best(
          channelViewers(data, channel),
          (member) => member.displayName,
          query,
        ).take(maxSuggestions - others.length))
          MemberSuggestion(member, role: _role(data, member)),
        ...others,
      ];
    case '#':
      final visible = data.channels.values.where(
        (candidate) =>
            candidate.kind.isTextLike &&
            data.permissionsIn(candidate.id).has(Permissions.viewChannel),
      );
      return [
        for (final found in _best(visible, (c) => c.name, query))
          ChannelSuggestion(found),
      ];
    case ':':
      return [
        for (final emoji in searchEmoji(token.query, limit: maxSuggestions))
          EmojiSuggestion(emoji, tone: skinTone),
      ];
  }
  return const [];
}

String? _role(ServerData data, Member member) {
  final role = data.highestRole(member);
  return role == null || role.id == data.info.everyoneRoleId ? null : role.name;
}
