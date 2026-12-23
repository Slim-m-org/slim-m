// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Sorts what differs between a copy and the server on Discord into the few
/// groups a person can act on.
library;

import 'package:slimm_api/api.dart';

import '../../../api_failure.dart';
import 'move_server_rights.dart';

/// Groups in the order they are shown: what somebody should do first.
enum ReportGroup {
  unreadable(
    'Your bot could not read',
    'Let the bot see these, then copy again.',
    warn: true,
  ),
  missing('Not copied', 'None of these came along.', warn: true),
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
  kept('Kept, but not shown', 'Saved with the copy for later.'),
  repaired('Found and fixed', 'Nothing to do.'),
  other('More differences', 'Also not the same as on Discord.');

  const ReportGroup(this.title, this.hint, {this.warn = false});

  final String title;
  final String hint;

  /// Something is missing until somebody acts.
  final bool warn;
}

ReportGroup reportGroupOf(String kind) => switch (kind) {
  'no_access' || 'not_read' => ReportGroup.unreadable,
  'channel_left_out' ||
  'file_missing' ||
  'emoji_left_out' ||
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
  'reply_without_original' ||
  'same_file_twice' ||
  'avatars' ||
  'picture' ||
  'bans' => ReportGroup.looks,
  'message_part' || 'kept_only' => ReportGroup.kept,
  'repaired' => ReportGroup.repaired,
  _ => ReportGroup.other,
};

/// [differences] by group, empty groups left out.
Map<ReportGroup, List<DiscordImportDifference>> groupedReport(
  List<DiscordImportDifference> differences,
) {
  final found = <ReportGroup, List<DiscordImportDifference>>{};
  for (final difference in differences) {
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

/// One difference as a person reads it. The server's subject is often its own
/// word for a kind of thing (`sticker_items`, `bans`) and no name.
({String title, String? detail}) reportLine(DiscordImportDifference d) {
  final said = d.detail.startsWith('slim-m')
      ? '${d.detail}.'
      : sentenceCase(d.detail);
  final thing = d.subject.isEmpty
      ? said
      : _parts[d.subject] ??
            '${d.subject[0].toUpperCase()}${d.subject.substring(1)}'
                .replaceAll('_', ' ')
                .replaceAll('-', ' ');
  return switch (d.kind) {
    'message_part' || 'kept_only' => (title: thing, detail: null),
    'bans' ||
    'avatars' ||
    'reply_without_original' ||
    'same_file_twice' => (title: said, detail: null),
    'time_moved' => (
      title: 'Messages with a later time',
      detail:
          'Said on Discord before something that was written here, so they '
          'show the time of the message above.',
    ),
    'picture' => (title: thing, detail: said),
    'everyone_held_back' => (
      title: 'Allowed on Discord, not here: ${d.detail}.',
      detail: null,
    ),
    'everyone_kept' => (title: said, detail: null),
    'role_rights' => (title: d.subject, detail: rightsWithoutAPlace(d.detail)),
    // A channel, which can be called like one of the parts.
    'not_read' when d.detail == 'pins' => (
      title: d.subject,
      detail: 'Its messages are here, its pins are not.',
    ),
    'not_read' => (title: thing, detail: said),
    'no_room' => (
      title: d.subject,
      detail: 'No place was left between the messages around them.',
    ),
    'lost' => (
      title: d.subject,
      detail: 'Discord showed them, and they are not here.',
    ),
    _ when d.subject.isEmpty => (title: said, detail: null),
    _ => (title: d.subject, detail: said.isEmpty ? null : said),
  };
}
