// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
library;

import 'dart:async';
import 'client.dart';
import 'client_transport.dart';
import 'models_users.dart';

/// One bot, as the admin surface lists it. Never carries a token.
class Bot {
  const Bot({
    required this.userId,
    required this.username,
    required this.displayName,
    required this.createdAt,
    required this.permissions,
    this.tokenName,
    this.tokenLastUsedAt,
    this.roleId,
    this.prefix,
    this.discordRights = const [],
    this.online = false,
    this.callTilePictureUpdatedAt,
  });

  factory Bot.fromJson(Map<String, dynamic> json) => Bot(
        userId: json['user_id'] as String,
        username: json['username'] as String,
        displayName: json['display_name'] as String,
        createdAt: json['created_at'] as int,
        tokenName: json['token_name'] as String?,
        tokenLastUsedAt: json['token_last_used_at'] as int?,
        roleId: json['role_id'] as String?,
        permissions: json['permissions'] as int,
        prefix: json['prefix'] as String?,
        discordRights: (json['discord_rights'] as List<dynamic>?)
                ?.map((right) => right as String)
                .toList(growable: false) ??
            const [],
        online: json['online'] as bool? ?? false,
        callTilePictureUpdatedAt: json['call_tile_picture_updated_at'] as int?,
      );

  final String userId;
  final String username;
  final String displayName;
  final int createdAt;

  /// Null once the token is revoked, which is how a reader tells a live bot
  /// from one that is only still listed for its authorship.
  final String? tokenName;

  /// Written at most once a minute server-side, so it is a recency hint and
  /// not an exact last-call time.
  final int? tokenLastUsedAt;

  /// The bot's own role; null while it is granted no permissions (it holds the shared Bots role).
  final String? roleId;

  /// What the managed role currently grants.
  final int permissions;

  /// The command prefix assigned to this bot; null until one is assigned.
  final String? prefix;

  /// What the bot may do through the Discord-compatible API beside its role: [manageWebhooks],
  /// [manageThreads], or a name a newer server added.
  final List<String> discordRights;

  static const manageWebhooks = 'manage_webhooks';
  static const manageThreads = 'manage_threads';

  /// The bot holds a live socket right now, hidden or not.
  final bool online;

  /// Its call tile picture's version, also one its profile does not name for being out of use.
  final int? callTilePictureUpdatedAt;

  bool get isRevoked => tokenName == null;
}

/// A freshly created bot, and the only time its token is ever legible.
class NewBot {
  const NewBot({required this.bot, required this.token, this.discordToken});

  factory NewBot.fromJson(Map<String, dynamic> json) => NewBot(
        bot: Bot.fromJson(json['bot'] as Map<String, dynamic>),
        token: json['token'] as String,
        discordToken: json['discord_token'] as String?,
      );

  final Bot bot;

  /// Shown once and unrecoverable afterwards: the server stores only a hash.
  final String token;

  /// The same token in Discord's shape, for a bot written for Discord. Null from an older server.
  final String? discordToken;
}

/// The `code` of a 409 from [SlimmApiBots.announceToBot].
const String botNotConnectedCode = 'bot_not_connected';

/// Bots: provisioning, listing and revoking, the `bots` tag.
///
/// All three need MANAGE_SERVER, and creating one additionally needs the caller
/// not to be a bot - see `docs/decisions/0028-bot-accounts.md` for why a bot
/// may not provision a bot.
extension SlimmApiBots on SlimmApi {
  /// Bots in the deployment, newest first. A revoked bot that is still a
  /// member is still listed; one also removed from the Space is not, unless
  /// [includeRemoved] is true - it is already gone from [listMembers].
  Future<List<Bot>> listBots({bool includeRemoved = false}) async {
    final json = await send(
      'GET',
      '/bots',
      query: includeRemoved ? const {'include_removed': 'true'} : null,
    );
    return (json as List<dynamic>)
        .map((entry) => Bot.fromJson(entry as Map<String, dynamic>))
        .toList(growable: false);
  }

  /// Creates a bot and returns it with its token, shown only this once.
  ///
  /// [password] is the caller's own, required when the bot will hold ADMINISTRATOR.
  Future<NewBot> createBot(
    String username, {
    String? displayName,
    int permissions = 0,
    List<String> discordRights = const [],
    String? prefix,
    String? password,
  }) async {
    final json = await send(
      'POST',
      '/bots',
      body: {
        'username': username,
        if (displayName != null) 'display_name': displayName,
        'permissions': permissions,
        if (discordRights.isNotEmpty) 'discord_rights': discordRights,
        if (prefix != null) 'prefix': prefix,
        if (password != null) 'password': password,
      },
    );
    return NewBot.fromJson(json as Map<String, dynamic>);
  }

  /// A command prefix no live bot holds, for the create form to offer.
  Future<String> suggestedBotPrefix() async {
    final json = await send('GET', '/bots/suggested-prefix');
    return (json as Map<String, dynamic>)['prefix'] as String;
  }

  /// A member's effective permission bits. Bot accounts only, so the app never
  /// calls it; it is here for the wire contract.
  Future<int> memberPermissions(String userId) async {
    final json = await send('GET', '/members/$userId/permissions');
    return (json as Map<String, dynamic>)['permissions'] as int;
  }

  /// Revokes a bot's token and session, stopping it on its next request.
  Future<void> revokeBot(String botUserId) =>
      send('POST', '/bots/$botUserId/revoke', expectNoContent: true);

  /// Tells a connected Discord-style bot that it was removed and added again; nothing in the Space changes.
  ///
  /// A 409 with [botNotConnectedCode] when it has no such connection, a 429 with a wait when asked too often.
  Future<void> announceToBot(String botUserId) =>
      send('POST', '/bots/$botUserId/announce', expectNoContent: true);

  /// Replaces a bot's token and returns the new one, shown only this once.
  ///
  /// [password] is the caller's own, required when the bot holds ADMINISTRATOR.
  Future<NewBot> reissueBotToken(String botUserId, {String? password}) async {
    final json = await send(
      'POST',
      '/bots/$botUserId/token',
      body: password == null ? null : {'password': password},
    );
    return NewBot.fromJson(json as Map<String, dynamic>);
  }

  /// Replaces what a bot's managed role grants, and [Bot.discordRights] unless null.
  ///
  /// [password] is the caller's own, required when the result holds ADMINISTRATOR.
  Future<Bot> setBotPermissions(
    String botUserId,
    int permissions, {
    List<String>? discordRights,
    String? password,
  }) async {
    final json = await send(
      'PATCH',
      '/bots/$botUserId/permissions',
      body: {
        'permissions': permissions,
        if (discordRights != null) 'discord_rights': discordRights,
        if (password != null) 'password': password,
      },
    );
    return Bot.fromJson(json as Map<String, dynamic>);
  }

  /// Moves a bot to another command prefix; refused with a 409 naming the
  /// commands another live bot already answers to under it.
  Future<Bot> setBotPrefix(String botUserId, String prefix) async {
    final json = await send(
      'PATCH',
      '/bots/$botUserId/prefix',
      body: {'prefix': prefix},
    );
    return Bot.fromJson(json as Map<String, dynamic>);
  }

  /// Uploads (or replaces) a bot's avatar, as somebody who manages the bot.
  Future<UserProfile> uploadBotAvatar(String botUserId, List<int> bytes) async {
    final json = await send('POST', '/bots/$botUserId/avatar', bytes: bytes);
    return UserProfile.fromJson(json as Map<String, dynamic>);
  }

  /// Removes a bot's avatar.
  Future<void> deleteBotAvatar(String botUserId) =>
      send('DELETE', '/bots/$botUserId/avatar', expectNoContent: true);

  /// Uploads (or replaces) a bot's profile banner, an image or a gif.
  Future<UserProfile> uploadBotBanner(String botUserId, List<int> bytes) async {
    final json = await send('POST', '/bots/$botUserId/banner', bytes: bytes);
    return UserProfile.fromJson(json as Map<String, dynamic>);
  }

  /// Removes a bot's banner, so its profile colour shows again.
  Future<void> deleteBotBanner(String botUserId) =>
      send('DELETE', '/bots/$botUserId/banner', expectNoContent: true);

  /// Uploads (or replaces) the picture on a bot's call tile.
  Future<UserProfile> uploadBotCallTilePicture(
    String botUserId,
    List<int> bytes,
  ) async {
    final json = await send(
      'POST',
      '/bots/$botUserId/call-tile-picture',
      bytes: bytes,
    );
    return UserProfile.fromJson(json as Map<String, dynamic>);
  }

  /// Removes the picture on a bot's call tile.
  Future<void> deleteBotCallTilePicture(String botUserId) => send(
        'DELETE',
        '/bots/$botUserId/call-tile-picture',
        expectNoContent: true,
      );
}
