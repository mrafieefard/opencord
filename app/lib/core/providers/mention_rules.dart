import 'package:opencord/core/mention_tokens.dart';
import 'package:opencord/core/model/message.dart';
import 'package:opencord/core/model/permissions.dart';
import 'package:opencord/core/providers/server_state.dart';

final _code = RegExp(r'```[\s\S]*?```|`[^`\n]*`');
final _everyone = RegExp(
  r'(?<![\p{L}\p{N}_])@everyone(?![\p{L}\p{N}_])',
  unicode: true,
);

/// Whether [message] mentions the user: by tag, by one of their roles, or
/// with @everyone. Role and @everyone mentions only count from an author
/// allowed to use them (a role also when anyone may mention it), since the
/// server does not look at message text. Mentions inside code do not count.
bool mentionsMe(Message message, ServerData data) {
  final text = message.content.replaceAll(_code, ' ');
  final selfId = data.self.id;
  if (text.contains('<@$selfId>')) return true;
  if (message.authorId == selfId) return false;
  final author = data.members[message.authorId];
  if (author == null) return false;
  final mayMentionAll = data
      .contextFor(author)
      .inChannel(data.channels[message.channelId]?.overwrites ?? const [])
      .has(Permissions.mentionEveryone);
  if (mayMentionAll && _everyone.hasMatch(text)) return true;
  final everyoneRole = data.info.everyoneRoleId;
  final roles = data.selfMember?.roleIds ?? const [];
  return roleMentionToken.allMatches(text).any((match) {
    final id = mentionId(match[1]!);
    if (id == everyoneRole) return mayMentionAll;
    if (id == null || !roles.contains(id)) return false;
    return mayMentionAll || (data.roles[id]?.mentionable ?? false);
  });
}

/// The roles the user may mention in a channel: every role with
/// "mention everyone" there, otherwise those anyone may mention. The
/// @everyone role is mentioned as the word, not as a role.
Map<int, String> mentionableRoles(ServerData data, int channelId) {
  final all = data.permissionsIn(channelId).has(Permissions.mentionEveryone);
  return {
    for (final role in data.roles.values)
      if (role.id != data.info.everyoneRoleId && (all || role.mentionable))
        role.id: role.name,
  };
}
