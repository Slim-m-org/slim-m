// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Every action the audit log puts into words, and which of them a search text
/// is about: the server knows the names in a row but not the sentence around them.
library;

import 'package:slimm_api/api.dart' as api;

import 'admin_audit_wording.dart';

/// The server takes no more in one request.
const _mostAtOnce = 100;

const auditActions = <String>[
  'space.update',
  'space.join_gate',
  'space.analytics',
  'space.retention',
  'space.canvas_cap',
  'space.video_limits',
  'space.screen_share',
  'space.link_previews',
  'space.server_logs_download',
  'space.attachment_limit',
  'space.media_compression',
  'space.smaller_files_start',
  'space.smaller_files_pause',
  'space.setup_complete',
  'space.icon_set',
  'space.icon_clear',
  'space.banner_set',
  'space.banner_clear',
  'role.create',
  'role.reorder',
  'role.update',
  'role.delete',
  'role.assign',
  'role.unassign',
  'member.new_account_lift',
  'role.module_grant',
  'role.module_revoke',
  'role.preview',
  'bot.prefix',
  'bot.announce',
  'bot.avatar',
  'bot.avatar_remove',
  'bot.banner',
  'bot.banner_remove',
  'bot.call_tile_picture',
  'bot.call_tile_picture_remove',
  'webhook.avatar',
  'webhook.avatar_remove',
  'channel.create',
  'channel.reorder',
  'channel.update',
  'channel.delete',
  'channel.retention',
  'channel.room',
  'channel.overwrites',
  'channel.overwrites_sync',
  'channel.private_thread',
  'channel.thread_lock',
  'channel.thread_edit',
  'channel.overwrite_set',
  'channel.overwrite_clear',
  'channel.canvas_export',
  'poll.close',
  'space.emoji_limit',
  'category.create',
  'category.update',
  'category.delete',
  'category.overwrites',
  'category.overwrites_sync',
  'category.reorder',
  'invite.create',
  'invite.role',
  'invite.revoke',
  'emoji.create',
  'emoji.bulk_create',
  'emoji.rename',
  'emoji.delete',
  'soundboard.create',
  'soundboard.rename',
  'soundboard.delete',
  'module.install',
  'module.install_file',
  'module.uninstall',
  'module.enable',
  'module.disable',
  'module.schedule_channel',
  'module.call_audio_channels',
  'module.clear_storage',
  'module.connector_token',
  'module.settings',
  'module.hook',
  'module.auto_disable',
  'discord_import.begin',
  'discord_import.code',
  'discord_import.token',
  'discord_import.begin_slack',
  'discord_import.start',
  'discord_import.pause',
  'discord_import.cancel',
  'discord_import.names',
  'discord_import.remove',
  'discord_import.gone',
  'discord_import.erase',
  'discord_link.begin',
  'discord_link.code',
  'discord_link.options',
  'discord_link.start',
  'discord_link.pause',
  'discord_link.deletes',
  'discord_link.dismiss',
  'discord_link.channel',
  'discord_link.stop',
  'module_source.add',
  'module_source.remove',
  'module.incompatible_disable',
  'space.afk',
  'space.encrypted_calls',
  'space.uplink_test',
  'space.export',
  'space.export_download',
  'invite.revoke_members',
  'theme.delete',
  'theme.set_default',
];

/// The actions whose sentence holds [text], with nothing named in it.
List<String> auditActionsSaying(String text) {
  final wanted = api.foldMarks(text.trim());
  if (wanted.isEmpty) return const [];
  return [
    for (final action in auditActions)
      if (_sentences(action).any((said) => said.contains(wanted))) action,
  ].take(_mostAtOnce).toList();
}

/// Without a name, and as a rename where a change of only the name reads as one.
Iterable<String> _sentences(String action) =>
    [
      const <String, dynamic>{},
      const <String, dynamic>{
        'fields': ['name'],
        'name': '',
      },
    ].map(
      (detail) => api.foldMarks(
        describeAdminChange(
          api.AdminChange(
            id: 0,
            actorId: null,
            action: action,
            targetId: null,
            detail: detail,
            createdAt: 0,
          ),
          const AuditNames(),
        ),
      ),
    );
