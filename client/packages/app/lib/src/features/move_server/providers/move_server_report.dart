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
  missing('Not copied', 'These are still on Discord only.', warn: true),
  hidden(
    'Only administrators see these',
    'Somebody on Discord cannot read their history; open them yourself.',
    warn: true,
  ),
  rights('Rights that differ', 'Read these before you invite people.'),
  everyone(
    'What everyone may do',
    'Allowed for everyone on Discord, not here.',
  ),
  closed(
    'Nothing new copied',
    'Fewer people may read these on Discord than here.',
  ),
  gone(
    'Deleted on Discord, kept here',
    'Many messages are gone there; have a look.',
  ),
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
  'thread_unplaced' ||
  'thread_hidden' ||
  'count' => ReportGroup.missing,
  'history_hidden' => ReportGroup.hidden,
  'role_rights' ||
  'role_rules' ||
  'rule_rights' ||
  'managed_role' ||
  'age_restricted' ||
  'private_thread' => ReportGroup.rights,
  'everyone_held_back' || 'everyone_kept' => ReportGroup.everyone,
  'closed_on_discord' => ReportGroup.closed,
  'many_gone' => ReportGroup.gone,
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

/// One difference as a person reads it. The server's subject is often its own
/// word for a kind of thing (`sticker_items`, `bans`) and no name.
({String title, String? detail}) reportLine(DiscordImportDifference d) {
  final said = d.detail.startsWith('slim-m')
      ? '${d.detail}.'
      : sentenceCase(d.detail);
  final thing = d.subject.isEmpty
      ? said
      : '${d.subject[0].toUpperCase()}${d.subject.substring(1)}'
            .replaceAll('_', ' ')
            .replaceAll('-', ' ');
  return switch (d.kind) {
    'message_part' || 'kept_only' => (title: thing, detail: null),
    'bans' ||
    'avatars' ||
    'reply_without_original' ||
    'same_file_twice' ||
    'time_moved' => (title: said, detail: null),
    'picture' => (title: thing, detail: said),
    'role_rights' => (title: d.subject, detail: rightsWithoutAPlace(d.detail)),
    _ when d.subject.isEmpty => (title: said, detail: null),
    _ => (title: d.subject, detail: said.isEmpty ? null : said),
  };
}
