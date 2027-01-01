// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The sentence for every audited action, and the name fallbacks for targets
/// that no longer exist.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/settings/providers/admin_audit_actions.dart';
import 'package:slimm_app/src/features/settings/providers/admin_audit_wording.dart';

api.AdminChange _change(
  String action, {
  int id = 1,
  String? target,
  Map<String, dynamic> detail = const {},
}) => api.AdminChange(
  id: id,
  actorId: 'a',
  action: action,
  targetId: target,
  detail: detail,
  createdAt: 0,
);

const _names = AuditNames(
  roles: {'r1': 'Moderators'},
  channels: {'c1': 'general'},
  categories: {'k1': 'Text'},
  emoji: {'e1': 'party'},
  users: {'u1': 'Ada'},
);

void main() {
  final table = <(api.AdminChange, String)>[
    (
      _change(
        'space.update',
        detail: {
          'fields': ['name', 'description'],
        },
      ),
      'changed Space settings: name, description',
    ),
    (_change('space.update'), 'changed Space settings'),
    (
      _change(
        'space.update',
        detail: {
          'fields': ['soundboard_enabled'],
        },
      ),
      'changed Space settings: soundboard enabled',
    ),
    (
      _change(
        'space.update',
        detail: {
          'fields': ['raised_hands_enabled'],
        },
      ),
      'changed Space settings: raised hands enabled',
    ),
    (_change('space.join_gate'), 'changed who can join'),
    (_change('space.analytics'), 'changed usage analytics'),
    (_change('space.retention'), 'changed how long messages are kept'),
    (_change('space.canvas_cap'), 'changed the canvas limit'),
    (_change('space.video_limits'), 'changed the video limits'),
    (_change('space.screen_share'), 'changed the screen share limit'),
    (_change('space.link_previews'), 'changed link previews'),
    (_change('space.server_logs_download'), 'downloaded the server logs'),
    (_change('space.attachment_limit'), 'changed the attachment size limit'),
    (_change('space.setup_complete'), 'finished the first-run setup'),
    (_change('space.icon_set'), 'set the Space picture'),
    (_change('space.icon_clear'), 'removed the Space picture'),
    (_change('space.banner_set'), 'set the Space banner'),
    (_change('space.banner_clear'), 'removed the Space banner'),
    (
      _change('role.create', target: 'r2', detail: {'name': 'Helpers'}),
      'created role Helpers',
    ),
    (_change('role.reorder'), 'reordered roles'),
    (
      _change(
        'invite.role',
        target: 'abc',
        detail: {
          'params': {'role_id': 'r1'},
        },
      ),
      'took role Moderators with invite abc',
    ),
    (_change('invite.role'), 'took a role with an invite'),
    (
      _change(
        'role.update',
        target: 'r1',
        detail: {
          'name': 'Moderators',
          'fields': ['name'],
        },
      ),
      'renamed role Moderators',
    ),
    (
      _change(
        'role.update',
        target: 'r1',
        detail: {
          'fields': ['permissions', 'color', 'color_rgb'],
        },
      ),
      'changed role Moderators: permissions, colour',
    ),
    (_change('role.delete', target: 'r1'), 'deleted role Moderators'),
    (
      _change(
        'role.assign',
        target: 'u1',
        detail: {
          'params': {'role_id': 'r1'},
        },
      ),
      'gave role Moderators to Ada',
    ),
    (
      _change(
        'role.unassign',
        target: 'u1',
        detail: {
          'params': {'role_id': 'r1'},
        },
      ),
      'removed role Moderators from Ada',
    ),
    (
      _change('role.module_grant', target: 'r1'),
      'granted a module permission to role Moderators',
    ),
    (
      _change('role.module_revoke', target: 'r1'),
      'revoked a module permission from role Moderators',
    ),
    (
      _change('role.preview', target: 'r1'),
      'viewed the server as role Moderators',
    ),
    (
      _change('channel.create', target: 'c9', detail: {'name': 'lounge'}),
      'created #lounge',
    ),
    (
      _change(
        'channel.private_thread',
        target: 'c9',
        detail: {'name': 'Ticket'},
      ),
      'started the private thread Ticket',
    ),
    (
      _change('channel.private_thread', target: 'c9'),
      'started a private thread',
    ),
    (
      _change(
        'channel.thread_edit',
        target: 'c1',
        detail: {
          'name': 'Solved',
          'fields': ['name'],
        },
      ),
      'renamed #Solved',
    ),
    (_change('channel.reorder'), 'reordered channels'),
    (
      _change(
        'channel.update',
        target: 'c1',
        detail: {
          'name': 'general',
          'fields': ['name'],
        },
      ),
      'renamed #general',
    ),
    (
      _change(
        'channel.update',
        target: 'c1',
        detail: {
          'fields': ['topic'],
        },
      ),
      'changed #general: topic',
    ),
    (_change('channel.delete', target: 'c1'), 'deleted #general'),
    (
      _change('channel.retention', target: 'c1'),
      'changed retention on #general',
    ),
    (
      _change('channel.room', target: 'c1'),
      'changed room settings on #general',
    ),
    (
      _change('channel.overwrites', target: 'c1'),
      'changed permissions on #general',
    ),
    (
      _change('channel.overwrites_sync', target: 'c1'),
      'synced permissions on #general with its category',
    ),
    (
      _change('channel.overwrite_set', target: 'c1'),
      'set a permission override on #general',
    ),
    (
      _change('channel.overwrite_clear', target: 'c1'),
      'cleared a permission override on #general',
    ),
    (
      _change(
        'channel.overwrite_clear',
        target: 'c1',
        detail: {
          'params': {'kind': 'member', 'id': 'u1'},
        },
      ),
      'removed the permission override of Ada in #general',
    ),
    (
      _change(
        'channel.overwrite_set',
        target: 'c1',
        detail: {
          'params': {'kind': 'role', 'id': 'r1'},
        },
      ),
      'set a permission override for role Moderators in #general',
    ),
    (
      _change('category.create', target: 'k9', detail: {'name': 'Voice'}),
      'created category Voice',
    ),
    (
      _change(
        'category.update',
        target: 'k1',
        detail: {
          'name': 'Text',
          'fields': ['name'],
        },
      ),
      'renamed category Text',
    ),
    (_change('category.delete', target: 'k1'), 'deleted category Text'),
    (
      _change('category.overwrites', target: 'k1'),
      'changed permissions on category Text',
    ),
    (
      _change('category.overwrites_sync', target: 'k1'),
      'synced permissions on category Text with its parent category',
    ),
    (_change('category.reorder'), 'reordered categories'),
    (
      _change('bot.prefix', target: 'u1', detail: {'prefix': '~'}),
      'changed the prefix of Ada to ~',
    ),
    (_change('bot.prefix', target: 'u1'), 'changed the prefix of Ada'),
    (_change('bot.announce', target: 'u1'), 'announced the Space to Ada again'),
    (_change('bot.avatar', target: 'u1'), 'changed the picture of Ada'),
    (_change('bot.avatar_remove', target: 'u1'), 'removed the picture of Ada'),
    (_change('bot.banner', target: 'u1'), 'changed the banner of Ada'),
    (_change('bot.banner_remove', target: 'u1'), 'removed the banner of Ada'),
    (
      _change('bot.call_tile_picture', target: 'u1'),
      'changed the call tile picture of Ada',
    ),
    (
      _change('bot.call_tile_picture_remove', target: 'u1'),
      'removed the call tile picture of Ada',
    ),
    (
      _change('webhook.avatar', target: 'w1'),
      'changed the picture of a webhook',
    ),
    (
      _change('webhook.avatar_remove', target: 'w1'),
      'removed the picture of a webhook',
    ),
    (_change('invite.create', target: 'abc'), 'created an invite'),
    (_change('invite.revoke', target: 'abc'), 'revoked invite abc'),
    (_change('emoji.create', target: 'e1'), 'added :party:'),
    (_change('emoji.bulk_create'), 'added several emoji'),
    (_change('soundboard.create'), 'added a soundboard clip'),
    (_change('soundboard.rename', target: 'c1'), 'renamed a soundboard clip'),
    (
      _change(
        'soundboard.rename',
        target: 'c1',
        detail: {
          'fields': ['emoji'],
        },
      ),
      'changed a soundboard clip: emoji',
    ),
    (
      _change(
        'soundboard.rename',
        target: 'c1',
        detail: {
          'fields': ['name', 'emoji'],
          'name': 'honk',
        },
      ),
      'changed a soundboard clip: name, emoji',
    ),
    (_change('soundboard.delete', target: 'c1'), 'removed a soundboard clip'),
    (
      _change('emoji.rename', target: 'e1', detail: {'name': 'fiesta'}),
      'renamed an emoji to :fiesta:',
    ),
    (_change('emoji.rename', target: 'e1'), 'renamed an emoji'),
    (_change('emoji.delete', target: 'e1'), 'deleted :party:'),
    (_change('module.install', target: 'polls'), 'installed module polls'),
    (
      _change(
        'module.install',
        target: 'xp',
        detail: {
          'approved': ['data.store', 'events'],
          'local_network': true,
        },
      ),
      'installed module xp, approved for data.store, events, local network',
    ),
    (
      _change('module.install', target: 'xp', detail: {'approved': <String>[]}),
      'installed module xp',
    ),
    (
      _change('module.clear_storage', target: 'polls'),
      'cleared the stored data of module polls',
    ),
    (
      _change('module.settings', target: 'polls'),
      'changed the settings of module polls',
    ),
    (
      _change('module.connector_token', target: 'jellyfin'),
      'replaced the token of module jellyfin',
    ),
    (
      _change('module.auto_disable', target: 'polls'),
      'turned off module polls after repeated failures',
    ),
    (_change('module.uninstall', target: 'polls'), 'removed module polls'),
    (_change('module.enable', target: 'polls'), 'turned on module polls'),
    (_change('module.disable', target: 'polls'), 'turned off module polls'),
    (
      _change('module.schedule_channel', target: 'polls'),
      'set the schedule channel for module polls',
    ),
    (_change('module_source.add'), 'added a module source'),
    (_change('module_source.remove'), 'removed a module source'),
  ];

  for (final (change, expected) in table) {
    test('${change.action}: $expected', () {
      expect(describeAdminChange(change, _names), expected);
    });
  }

  test('a poll somebody closed names its author and channel', () {
    const detail = {'author_id': 'u1', 'channel_id': 'c1'};
    expect(
      describeAdminChange(_change('poll.close', detail: detail), _names),
      'closed a poll by Ada in #general',
    );
    expect(describeAdminChange(_change('poll.close'), _names), 'closed a poll');
  });

  test('a search text finds the actions whose sentence holds it', () {
    expect(auditActionsSaying('Discord'), [
      for (final action in auditActions)
        if (action.startsWith('discord_link.') ||
            action.startsWith('discord_import.') &&
                action != 'discord_import.begin_slack')
          action,
    ]);
    expect(
      auditActionsSaying('Slack'),
      containsAll(['discord_import.begin_slack', 'discord_import.remove']),
    );
    expect(auditActionsSaying('renamed'), contains('channel.update'));
    expect(auditActionsSaying('  '), isEmpty);
    expect(
      {
        for (final (change, _) in table) change.action,
      }.difference(auditActions.toSet()),
      isEmpty,
    );
  });

  test('an unknown action reads as a neutral line', () {
    expect(
      describeAdminChange(_change('widget.do_thing'), _names),
      'made a change (widget do thing)',
    );
  });

  group('deleted targets', () {
    test('use the name an earlier entry in the log recorded', () {
      final log = [
        _change('channel.delete', id: 3, target: 'gone'),
        _change(
          'channel.update',
          id: 2,
          target: 'gone',
          detail: {'name': 'renamed'},
        ),
        _change(
          'channel.create',
          id: 1,
          target: 'gone',
          detail: {'name': 'first'},
        ),
      ];
      final names = AuditNames(logged: AuditNames.loggedNames(log));
      expect(describeAdminChange(log.first, names), 'deleted #renamed');
    });

    test('fall back to a short generic when nothing names them', () {
      const empty = AuditNames();
      expect(
        describeAdminChange(_change('channel.delete', target: 'x'), empty),
        'deleted a channel',
      );
      expect(
        describeAdminChange(_change('role.delete', target: 'x'), empty),
        'deleted a role',
      );
      expect(
        describeAdminChange(_change('category.delete', target: 'x'), empty),
        'deleted a category',
      );
      expect(
        describeAdminChange(_change('emoji.delete', target: 'x'), empty),
        'deleted an emoji',
      );
      expect(
        describeAdminChange(_change('role.assign', target: 'x'), empty),
        'gave a role to a member',
      );
    });
  });
}
