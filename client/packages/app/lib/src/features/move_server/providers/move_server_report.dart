// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Sorts what differs between a copy and the server on Discord into the few
/// groups a person can act on.
library;

import 'package:slimm_api/api.dart';

import '../../../api_failure.dart';
import '../../../format.dart';
import 'move_server_rights.dart';

/// Groups in the order they are shown: what somebody should do first.
enum ReportGroup {
  unreadable(
    'The bot could not read',
    'Let the bot see these, then copy again.',
    warn: true,
  ),
  missing('Not copied', 'None of these were copied.', warn: true),
  unseen(
    'Copied, but nobody sees them',
    'No message here leads to these threads.',
    warn: true,
  ),
  hidden(
    'Some people do not see these',
    'Letting them in shows a past they cannot read on Discord.',
    warn: true,
  ),
  rights('Rights that differ', 'Read these before you invite people.'),
  everyone('What everyone may do', 'Not the same as on Discord.'),
  closed(
    'Nothing new copied',
    'Fewer people read these on Discord. Make them as strict here first.',
  ),
  gone('Gone on Discord, kept here', 'They stay until you delete them.'),
  looks('Looks different', 'Copied, but not the same as on Discord.'),
  messages(
    'Parts of messages left out',
    'The messages are here, without these parts.',
  ),
  never('Never copied', 'Left out on purpose. Nothing to do.'),
  setUp('Not taken over', 'Set up here yourself what you still need.'),
  emptied(
    'Removed here as well',
    'Discord no longer shows messages in these channels.',
  ),
  repaired('Added on a second look', 'Nothing to do.'),
  came('Emoji, stickers and sounds', 'These were copied.'),
  other('More differences', 'Also not the same as on Discord.');

  const ReportGroup(this.title, this.hint, {this.warn = false});

  final String title;
  final String hint;

  /// Something is missing until somebody acts.
  final bool warn;
}

/// What to do about [group] after [import]. Nobody can let the host's bot see
/// more once it has left.
String hintOf(ReportGroup group, DiscordImport import) =>
    group == ReportGroup.unreadable && import.botOfHost
    ? 'They were hidden from the bot, so they stay on Discord.'
    : group.hint;

ReportGroup reportGroupOf(String kind) => switch (kind) {
  'no_access' || 'not_read' => ReportGroup.unreadable,
  'channel_left_out' ||
  'files_failed' ||
  'file_missing' ||
  'slack_files_gone' ||
  'slack_unreadable' ||
  'emoji_left_out' ||
  'sticker_left_out' ||
  'sound_left_out' ||
  'no_room' ||
  'lost' ||
  'id_taken' ||
  'private_threads_left_out' ||
  'count' => ReportGroup.missing,
  'thread_hidden' || 'thread_unplaced' => ReportGroup.unseen,
  'history_hidden' => ReportGroup.hidden,
  'role_rights' ||
  'role_rules' ||
  'rule_rights' ||
  'managed_role' ||
  'age_restricted' ||
  'thread_members' => ReportGroup.rights,
  'everyone_held_back' || 'everyone_kept' => ReportGroup.everyone,
  'closed_on_discord' => ReportGroup.closed,
  'many_gone' || 'nearly_all_gone' || 'channel_gone' => ReportGroup.gone,
  'announcement' ||
  'stage' ||
  'forum' ||
  'name_cut' ||
  'topic_cut' ||
  'time_moved' ||
  'emoji_renamed' ||
  'sticker_renamed' ||
  'sound_renamed' ||
  'reply_without_original' ||
  'same_file_twice' ||
  'avatars' ||
  'picture' ||
  'bans' => ReportGroup.looks,
  'kept_only' => ReportGroup.setUp,
  _ when _leftBehind.containsKey(kind) => ReportGroup.never,
  'emptied' => ReportGroup.emptied,
  'repaired' => ReportGroup.repaired,
  'emoji_copied' ||
  'stickers_as_emoji' ||
  'sounds_copied' ||
  'emoji_limit_raised' => ReportGroup.came,
  _ when _messageParts.containsKey(kind) => ReportGroup.messages,
  _ => ReportGroup.other,
};

/// What nobody misses: channels left out on purpose, and entries of older
/// reports that only counted the server's own fields or everyday changes.
bool _isNoLoss(DiscordImportDifference d) =>
    d.kind == 'message_part' ||
    d.kind == 'channel_left_out' && d.detail == 'not chosen' ||
    d.kind == 'repaired' && RegExp(r'\b0 added\b').hasMatch(d.detail);

/// [differences] by group, empty groups left out.
Map<ReportGroup, List<DiscordImportDifference>> groupedReport(
  List<DiscordImportDifference> differences,
) {
  final found = <ReportGroup, List<DiscordImportDifference>>{};
  for (final difference in differences.where((d) => !_isNoLoss(d))) {
    (found[reportGroupOf(difference.kind)] ??= []).add(difference);
  }
  return {
    for (final group in ReportGroup.values)
      if (found[group] case final list?) group: list,
  };
}

/// Discord's own words for parts of a server, as a person knows them.
const _parts = {
  'members': 'The list of members',
  'bans': 'The list of bans',
  'scheduled-events': 'Events',
  'soundboard-sounds': 'Soundboard',
  'webhooks': 'Webhooks',
  'auto-moderation/rules': 'AutoMod rules',
  'onboarding': 'Onboarding',
  'welcome-screen': 'Welcome screen',
};

/// What messages had on Discord and do not show here, by the kind that counts it.
const _messageParts = {
  'file_descriptions': ('Descriptions of files', 'The files are here.'),
  'bot_buttons': (
    'Buttons and menus of bots',
    'They only work on Discord, with their bot.',
  ),
  'poll_emoji': (
    'Emoji of poll answers',
    'The answers are here, their emoji is not in this Space.',
  ),
  'reaction_emoji': (
    'Reactions with an unknown emoji',
    'The emoji is not in this Space.',
  ),
  'moving_stickers': ('Moving stickers', 'There is no picture of them here.'),
  'card_parts': (
    'Small icons and videos in cards of bots',
    'The cards are here.',
  ),
  'command_use': (
    'Who used a command',
    'The answers of the bots are here and do not say it.',
  ),
  'activity_invites': ('Invitations to a game', 'Nobody can join them here.'),
  'unknown_parts': (
    'Something slim-m does not know',
    'The rest of these messages is here.',
  ),
};

/// What an export from Slack holds and no copy takes.
const _leftBehind = {
  'slack_direct': (
    'Direct messages',
    'Conversations between single people stay private.',
  ),
  'slack_system': (
    'Lines by Slack itself',
    'Such as who joined or renamed a channel.',
  ),
  'slack_earlier': ('Deleted messages and earlier versions', null),
  'slack_canvases': ('Canvases', 'There is no place for them here.'),
};

/// Kinds whose line says its number itself.
const saysItsNumber = {
  'files_failed',
  'emoji_copied',
  'stickers_as_emoji',
  'sounds_copied',
};

/// Kinds about a channel, whose bare name does not say that it is one.
const _aboutChannel = {
  'announcement',
  'forum',
  'topic_cut',
  'age_restricted',
  'history_hidden',
  'closed_on_discord',
  'private_threads_left_out',
  'starting_channel',
};

String _thing(String subject) =>
    _parts[subject] ??
    '${subject[0].toUpperCase()}${subject.substring(1)}'
        .replaceAll('_', ' ')
        .replaceAll('-', ' ');

/// One difference as a person reads it. The server's subject is often its own
/// word for a kind of thing (`bans`) and no name.
({String title, String? detail}) reportLine(DiscordImportDifference d) {
  if (_messageParts[d.kind] case (final title, final detail)?) {
    return (title: title, detail: detail);
  }
  if (_leftBehind[d.kind] case (final title, final detail)?) {
    return (title: title, detail: detail);
  }
  final said = d.detail.startsWith('slim-m')
      ? '${d.detail}.'
      : sentenceCase(d.detail);
  final name = d.subject;
  if (name.isEmpty) return (title: said, detail: null);
  return switch (d.kind) {
    'kept_only' => (title: _thing(name), detail: _onDiscord(d.detail)),
    'bans' ||
    'avatars' ||
    'everyone_kept' ||
    'kept_as_here' ||
    'reply_without_original' ||
    'same_file_twice' => (title: said, detail: null),
    'time_moved' => (
      title: 'Messages with a later time',
      detail:
          'Said on Discord before something that was written here, so they '
          'show the time of the message above.',
    ),
    'picture' => (title: _thing(name), detail: said),
    'slack_files_gone' => (
      title: 'Files Slack has no more',
      detail: 'The messages name them.',
    ),
    'slack_unreadable' => (
      title: 'Damaged messages',
      detail: 'They could not be read in the export.',
    ),
    'everyone_held_back' => (
      title: 'Allowed on Discord, not here: ${d.detail}.',
      detail: null,
    ),
    'role_rights' => (
      title: _role(name),
      detail: rightsWithoutAPlace(d.detail),
    ),
    'managed_role' => (
      title: _role(name),
      detail: 'Came with a bot or a subscription. Here you give it by hand.',
    ),
    'emoji_renamed' => (
      title: 'Emoji :$name:',
      detail: 'Named :${_emojiName(d.detail)}: here.',
    ),
    'sticker_renamed' => (
      title: 'Sticker $name',
      detail: 'Named :${d.detail}: here.',
    ),
    'sound_renamed' => (
      title: 'Sound $name',
      detail: 'Named ${d.detail} here.',
    ),
    'emoji_left_out' => (title: 'Emoji :$name:', detail: said),
    'sticker_left_out' => (title: 'Sticker $name', detail: said),
    'sound_left_out' => (title: 'Sound $name', detail: said),
    'emoji_copied' => (title: countOf(d.count, 'emoji', 'emoji'), detail: null),
    'stickers_as_emoji' => (
      title: '${countOf(d.count, 'sticker', 'stickers')} copied as emoji',
      detail: 'They are in the emoji picker.',
    ),
    'sounds_copied' => (
      title: countOf(d.count, 'sound', 'sounds'),
      detail: 'They are in the soundboard.',
    ),
    'emoji_limit_raised' => (
      title: 'Emoji limit raised ${d.detail}',
      detail: 'Raise it further to add more of your own.',
    ),
    'files_failed' => (
      title: '${countOf(d.count, 'file', 'files')} could not be copied',
      detail: null,
    ),
    'file_missing' => (title: 'File $name', detail: said),
    // A channel, which can be called like one of the parts.
    'not_read' when d.detail == 'pins' => (
      title: name,
      detail: 'Its messages are here, its pins are not.',
    ),
    'not_read' => (title: _thing(name), detail: said),
    'no_room' => (
      title: name,
      detail: 'No place was left between the messages around them.',
    ),
    'lost' => (
      title: name,
      detail: 'Discord showed them, and they are not here.',
    ),
    'id_taken' => (
      title: name,
      detail: 'Messages with the same number are here already.',
    ),
    'emptied' => (title: name, detail: 'Messages removed here.'),
    'repaired' => (title: name, detail: 'Messages the first look had missed.'),
    'topic_cut' => (
      title: '#$name',
      detail: 'The topic is cut to 256 characters.',
    ),
    'forum' => (
      title: '#$name',
      detail: 'Each post is a message with a thread here.',
    ),
    _ when _aboutChannel.contains(d.kind) => (title: '#$name', detail: said),
    _ => (title: name, detail: said.isEmpty ? null : said),
  };
}

String _role(String name) => name.startsWith('@') ? name : 'Role $name';

/// The new name alone; a report from before that has it in a sentence.
String _emojiName(String detail) =>
    RegExp(r':([^:\s]+):').firstMatch(detail)?.group(1) ?? detail;

/// "3 kept beside the Space, shown nowhere" is a number and the server's words.
String? _onDiscord(String detail) {
  final count = RegExp(r'^\d+').firstMatch(detail)?.group(0);
  return switch (count) {
    null => null,
    '1' => 'Stays on Discord.',
    _ => '$count stay on Discord.',
  };
}
