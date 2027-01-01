// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The plain sentence for one audit-log row: what changed, named from the
/// local caches, then from the log itself once the thing is gone.
library;

import 'package:slimm_api/api.dart' as api;

import 'admin_audit_rights.dart';

/// Where a target's name comes from once the change itself carries none.
class AuditNames {
  const AuditNames({
    this.roles = const {},
    this.channels = const {},
    this.categories = const {},
    this.emoji = const {},
    this.users = const {},
    this.logged = const {},
  });

  final Map<String, String> roles;
  final Map<String, String> channels;
  final Map<String, String> categories;
  final Map<String, String> emoji;
  final Map<String, String> users;

  /// The newest name the loaded log recorded for each target id.
  final Map<String, String> logged;

  /// These names, plus what [changes] themselves recorded or came with.
  AuditNames withLogged(List<api.AdminChange> changes) => AuditNames(
    roles: {for (final c in changes) ...c.roleNames, ...roles},
    channels: channels,
    categories: categories,
    emoji: emoji,
    users: users,
    logged: {...logged, ...loggedNames(changes)},
  );

  /// The names the loaded [changes] recorded, for targets since deleted.
  static Map<String, String> loggedNames(List<api.AdminChange> changes) {
    final names = <String, String>{};
    // Newest first, so reversing lets the newest entry for an id win.
    for (final change in changes.reversed) {
      final id = change.targetId;
      final name = change.name;
      if (id != null && name != null) names[id] = name;
    }
    return names;
  }
}

/// The one thing a run of changes is about, for a line that cannot repeat one sentence.
String auditSubject(api.AdminChange change, AuditNames names) {
  final describer = _Describer(change, names);
  return switch (change.action.split('.').first) {
    'channel' => describer._channel(),
    'category' => describer._category(),
    'role' => describer._role(),
    'module' => describer._module(),
    'bot' => describer._user(),
    _ => 'one thing',
  };
}

/// "renamed role Moderators", "deleted channel #general": the sentence that
/// follows the actor's name.
String describeAdminChange(api.AdminChange change, AuditNames names) =>
    _Describer(change, names).sentence();

/// The "#channel" a change's sentence names, so a row can make it a filter.
String? namedChannel(api.AdminChange change, AuditNames names) {
  if (!change.action.startsWith('channel.')) return null;
  final name = _Describer(change, names)._name(names.channels);
  return name == null ? null : '#$name';
}

/// "name, description" from a request's field names.
String _fieldList(List<String> fields) =>
    fields.map(_fieldName).toSet().join(', ');

String _fieldName(String field) => switch (field) {
  'color' || 'color_rgb' => 'colour',
  _ => field.replaceAll('_', ' '),
};

String _humanise(String action) => action.replaceAll(RegExp(r'[._]'), ' ');

class _Describer {
  _Describer(this.change, this.names);

  final api.AdminChange change;
  final AuditNames names;

  String? get _target => change.targetId;

  String? _lookup(Map<String, String> cache, String? id) =>
      id == null ? null : cache[id] ?? names.logged[id];

  String? _name(Map<String, String> cache) =>
      change.name ?? _lookup(cache, _target);

  String _role([String? otherId]) {
    final name = otherId == null
        ? _name(names.roles)
        : _lookup(names.roles, otherId);
    return name == null ? 'a role' : 'role $name';
  }

  String _channel() {
    final name = _name(names.channels);
    return name == null ? 'a channel' : '#$name';
  }

  String _category() {
    final name = _name(names.categories);
    return name == null ? 'a category' : 'category $name';
  }

  String _emoji() {
    final name = _name(names.emoji);
    return name == null ? 'an emoji' : ':$name:';
  }

  String _emojiRename() {
    final name = change.detail['name'];
    return name is String ? 'renamed an emoji to :$name:' : 'renamed an emoji';
  }

  String _user() {
    final id = _target;
    return (id == null ? null : names.users[id]) ?? 'a member';
  }

  String _module() {
    final id = _target;
    final plain = id != null && id.length <= 40 && !id.contains(' ');
    return plain ? 'module $id' : 'a module';
  }

  /// "installed module polls", with what the admin approved it to use when the log kept that.
  String _install() {
    final approved = change.detail['approved'];
    final names = approved is List
        ? approved.whereType<String>().toList()
        : const <String>[];
    final local = change.detail['local_network'] == true;
    final grants = [...names, if (local) 'local network'];
    final base = 'installed ${_module()}';
    return grants.isEmpty ? base : '$base, approved for ${grants.join(', ')}';
  }

  String _emojiLimit() {
    final was = change.detail['from'];
    final now = change.detail['to'];
    if (was is! int || now is! int) return 'changed the custom emoji limit';
    String said(int limit) => limit == 0 ? 'none' : '$limit';
    return 'changed the custom emoji limit from ${said(was)} to ${said(now)}';
  }

  String _tookRole() {
    final role = _role(change.param('role_id'));
    final code = _target == null ? 'an invite' : 'invite $_target';
    return 'took $role with $code';
  }

  String _closedPoll() {
    final author = names.users[change.detail['author_id']];
    final channel = names.channels[change.detail['channel_id']];
    final whose = author == null ? 'a poll' : 'a poll by $author';
    return channel == null ? 'closed $whose' : 'closed $whose in #$channel';
  }

  String _botPrefix() {
    final prefix = change.detail['prefix'];
    return prefix is String
        ? 'changed the prefix of ${_user()} to $prefix'
        : 'changed the prefix of ${_user()}';
  }

  String _privateThread() {
    final name = _name(names.channels);
    return name == null
        ? 'started a private thread'
        : 'started the private thread $name';
  }

  bool get _onlyName {
    final fields = change.fields;
    return fields.length == 1 && fields.first == 'name';
  }

  String _changed(String subject) {
    final fields = change.fields;
    return fields.isEmpty
        ? 'changed $subject'
        : 'changed $subject: ${_fieldList(fields)}';
  }

  String _update(String subject) =>
      _onlyName && change.name != null ? 'renamed $subject' : _changed(subject);

  /// The clip update route also sets the emoji, which is not a rename.
  String _soundClipUpdate() => change.fields.contains('emoji')
      ? _changed('a soundboard clip')
      : 'renamed a soundboard clip';

  /// "denied Kit View channels in #voice", or [plain] for a row that did not record it.
  String _permissions(String where, String plain) {
    final said = describeOverwrites(change, names);
    return said == null ? plain : '$said $where';
  }

  /// A single set or clear; an old row names whose it was but not the rights.
  String _oneOverride(String verb, String plain) {
    final kind = change.param('kind');
    final id = change.param('id');
    if (change.overwrites.isNotEmpty || kind == null || id == null) {
      return _permissions('in ${_channel()}', '$plain on ${_channel()}');
    }
    return '$verb ${overwriteTarget(kind, id, names)} in ${_channel()}';
  }

  String _synced(String plain) {
    final said = describeOverwrites(change, names);
    return said == null ? plain : '$plain: $said';
  }

  String sentence() {
    if (!change.overwritesWithheld) return _sentence();
    final where = change.action.startsWith('channel.')
        ? _channel()
        : _category();
    return 'changed permissions in $where';
  }

  String _sentence() => switch (change.action) {
    'space.update' => _changed('Space settings'),
    'space.join_gate' => 'changed who can join',
    'space.analytics' => 'changed usage analytics',
    'space.retention' => 'changed how long messages are kept',
    'space.canvas_cap' => 'changed the canvas limit',
    'space.video_limits' => 'changed the video limits',
    'space.screen_share' => 'changed the screen share limit',
    'space.link_previews' => 'changed link previews',
    'space.server_logs_download' => 'downloaded the server logs',
    'space.attachment_limit' => 'changed the attachment size limit',
    'space.media_compression' => 'changed photo compression',
    'space.smaller_files_start' => 'started compressing stored media',
    'space.smaller_files_pause' => 'paused compressing stored media',
    'space.setup_complete' => 'finished the first-run setup',
    'space.icon_set' => 'set the Space picture',
    'space.icon_clear' => 'removed the Space picture',
    'space.banner_set' => 'set the Space banner',
    'space.banner_clear' => 'removed the Space banner',
    'role.create' => 'created ${_role()}',
    'role.reorder' => 'reordered roles',
    'role.update' => _update(_role()),
    'role.delete' => 'deleted ${_role()}',
    'role.assign' => 'gave ${_role(change.param('role_id'))} to ${_user()}',
    'role.unassign' =>
      'removed ${_role(change.param('role_id'))} from ${_user()}',
    'member.new_account_lift' =>
      'lifted the new account limits from ${_user()}',
    'role.module_grant' => 'granted a module permission to ${_role()}',
    'role.module_revoke' => 'revoked a module permission from ${_role()}',
    'role.preview' => 'viewed the server as ${_role()}',
    'bot.prefix' => _botPrefix(),
    'bot.announce' => 'announced the Space to ${_user()} again',
    'bot.avatar' => 'changed the picture of ${_user()}',
    'bot.avatar_remove' => 'removed the picture of ${_user()}',
    'bot.banner' => 'changed the banner of ${_user()}',
    'bot.banner_remove' => 'removed the banner of ${_user()}',
    'bot.call_tile_picture' => 'changed the call tile picture of ${_user()}',
    'bot.call_tile_picture_remove' =>
      'removed the call tile picture of ${_user()}',
    'webhook.avatar' => 'changed the picture of a webhook',
    'webhook.avatar_remove' => 'removed the picture of a webhook',
    'channel.create' => 'created ${_channel()}',
    'channel.reorder' => 'reordered channels',
    'channel.update' => _update(_channel()),
    'channel.delete' => 'deleted ${_channel()}',
    'channel.retention' => 'changed retention on ${_channel()}',
    'channel.room' => 'changed room settings on ${_channel()}',
    'channel.overwrites' => _permissions(
      'in ${_channel()}',
      'changed permissions on ${_channel()}',
    ),
    'channel.overwrites_sync' => _synced(
      'synced permissions on ${_channel()} with its category',
    ),
    'channel.private_thread' => _privateThread(),
    'channel.thread_lock' => 'locked or unlocked ${_channel()}',
    'channel.thread_edit' => _update(_channel()),
    'channel.overwrite_set' => _oneOverride(
      'set a permission override for',
      'set a permission override',
    ),
    'channel.overwrite_clear' => _oneOverride(
      'removed the permission override of',
      'cleared a permission override',
    ),
    'channel.canvas_export' => 'exported the canvas of ${_channel()}',
    'category.create' => 'created ${_category()}',
    'category.update' => _update(_category()),
    'category.delete' => 'deleted ${_category()}',
    'category.overwrites' => _permissions(
      'in ${_category()}',
      'changed permissions on ${_category()}',
    ),
    'category.overwrites_sync' => _synced(
      'synced permissions on ${_category()} with its parent category',
    ),
    'category.reorder' => 'reordered categories',
    'invite.create' => 'created an invite',
    'invite.role' => _tookRole(),
    'invite.revoke' =>
      _target == null ? 'revoked an invite' : 'revoked invite $_target',
    'emoji.create' => 'added ${_emoji()}',
    'emoji.bulk_create' => 'added several emoji',
    'emoji.rename' => _emojiRename(),
    'emoji.delete' => 'deleted ${_emoji()}',
    'soundboard.create' => 'added a soundboard clip',
    'soundboard.rename' => _soundClipUpdate(),
    'soundboard.delete' => 'removed a soundboard clip',
    'module.install' => _install(),
    'module.install_file' => 'installed a module from a file',
    'module.uninstall' => 'removed ${_module()}',
    'module.enable' => 'turned on ${_module()}',
    'module.disable' => 'turned off ${_module()}',
    'module.schedule_channel' => 'set the schedule channel for ${_module()}',
    'module.call_audio_channels' => 'changed which calls ${_module()} can hear',
    'module.clear_storage' => 'cleared the stored data of ${_module()}',
    'module.connector_token' => 'replaced the token of ${_module()}',
    'module.settings' => 'changed the settings of ${_module()}',
    'module.hook' => 'changed the checks of ${_module()}',
    'module.auto_disable' => 'turned off ${_module()} after repeated failures',
    'poll.close' => _closedPoll(),
    'space.emoji_limit' => _emojiLimit(),
    'discord_import.begin' => 'connected a Discord server to copy',
    'discord_import.begin_slack' => 'sent a Slack export to copy',
    'discord_import.code' => 'made a new code for the Discord server\'s owner',
    'discord_import.token' => 'gave the Discord copy a new token',
    'discord_import.start' => 'started a copy from Discord or Slack',
    'discord_import.pause' => 'paused a copy from Discord or Slack',
    'discord_import.cancel' => 'stopped a copy from Discord or Slack',
    'discord_import.names' =>
      'changed how people copied from Discord or Slack are shown',
    'discord_import.remove' => 'removed a copy from Discord or Slack',
    'discord_import.gone' =>
      'decided about a copied channel that is gone on Discord',
    'discord_import.erase' => 'removed a person copied from Discord or Slack',
    'discord_link.begin' => 'set up Discord sync',
    'discord_link.code' => "asked the Discord server's owner again",
    'discord_link.options' => 'changed what syncs from Discord',
    'discord_link.start' => 'started Discord sync',
    'discord_link.pause' => 'paused Discord sync',
    'discord_link.deletes' => 'resolved held message deletions with Discord',
    'discord_link.dismiss' => 'gave up a message that did not reach Discord',
    'discord_link.channel' => 'changed what a channel shares with Discord',
    'discord_link.stop' => 'stopped Discord sync',
    'module_source.add' => 'added a module source',
    'module_source.remove' => 'removed a module source',
    'module.incompatible_disable' =>
      'turned off ${_module()} because it no longer fits this server',
    'space.afk' => 'changed what happens to silent members',
    'space.encrypted_calls' => 'changed whether encrypted calls are allowed',
    'space.uplink_test' => 'ran the upload speed test',
    'space.export' => 'started an export of the Space',
    'space.export_download' => 'downloaded an export of the Space',
    'invite.revoke_members' => 'revoked invites members had made',
    'theme.delete' => 'deleted a theme',
    'theme.set_default' => 'changed the default theme',
    _ => 'made a change (${_humanise(change.action)})',
  };
}
