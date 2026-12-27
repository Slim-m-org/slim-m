// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
library;

import 'dart:async';
import 'exceptions.dart';
import 'models.dart';
import 'client.dart';
import 'client_transport.dart';

/// Linking accounts from other services to a member's profile.
extension SlimmApiLinkedAccounts on SlimmApi {
  Future<List<LinkedAccount>> myLinkedAccounts() async {
    final json = await send('GET', '/me/links');
    return _linkedAccounts(json);
  }

  /// The accounts [userId] linked, for their profile card.
  Future<List<LinkedAccount>> linkedAccountsOf(String userId) async {
    final json = await send('GET', '/users/$userId/links');
    return _linkedAccounts(json);
  }

  /// The picture the server stored for [userId]'s linked Discord account.
  /// Throws [NotFoundException] when there is none.
  Future<FetchedBytes> fetchLinkedDiscordAvatar(String userId) =>
      fetchBytes('/users/$userId/links/discord/avatar');

  /// Discord's authorize URL, to open in a browser. Throws
  /// [NotConfiguredException] when the server has no Discord application.
  Future<LinkStart> startDiscordLink() async {
    final json = await send('POST', '/me/links/discord/start');
    return LinkStart.fromJson(json as Map<String, dynamic>);
  }

  /// Finishes a Discord link with the handoff [code] the browser page showed.
  /// Throws [NotFoundException] when the code is wrong, expired, used, or from
  /// a link another member started, and [ConflictException] when that Discord
  /// account is linked to someone else here.
  Future<LinkedAccount> completeDiscordLink(String code) async {
    final json = await send(
      'POST',
      '/me/links/discord/complete',
      body: {'code': code},
    );
    return LinkedAccount.fromJson(json as Map<String, dynamic>);
  }

  Future<void> unlinkDiscord() =>
      send('DELETE', '/me/links/discord', expectNoContent: true);

  /// Slack's sign-in URL, to open in a browser. Throws
  /// [NotConfiguredException] when the server has no Slack application.
  Future<LinkStart> startSlackLink() async {
    final json = await send('POST', '/me/links/slack/start');
    return LinkStart.fromJson(json as Map<String, dynamic>);
  }

  /// Finishes a Slack link with the handoff [code] the browser page showed,
  /// failing the same ways [completeDiscordLink] does.
  Future<LinkedAccount> completeSlackLink(String code) async {
    final json = await send(
      'POST',
      '/me/links/slack/complete',
      body: {'code': code},
    );
    return LinkedAccount.fromJson(json as Map<String, dynamic>);
  }

  Future<void> unlinkSlack() =>
      send('DELETE', '/me/links/slack', expectNoContent: true);

  /// Steam's sign-in URL, to open in a browser. Throws
  /// [NotConfiguredException] when the server has no Steam key.
  Future<LinkStart> startSteamLink() async {
    final json = await send('POST', '/me/links/steam/start');
    return LinkStart.fromJson(json as Map<String, dynamic>);
  }

  /// Finishes a Steam link with the handoff [code] the browser page showed,
  /// failing the same ways [completeDiscordLink] does.
  Future<LinkedAccount> completeSteamLink(String code) async {
    final json = await send(
      'POST',
      '/me/links/steam/complete',
      body: {'code': code},
    );
    return LinkedAccount.fromJson(json as Map<String, dynamic>);
  }

  Future<void> unlinkSteam() =>
      send('DELETE', '/me/links/steam', expectNoContent: true);

  /// Turns showing the game being played on or off. Throws
  /// [NotFoundException] when Steam is not linked.
  Future<void> setSteamSharing({required bool enabled}) => send(
        'PUT',
        '/me/links/steam/sharing',
        body: {'enabled': enabled},
        expectNoContent: true,
      );

  List<LinkedAccount> _linkedAccounts(Object? json) => [
        for (final item in json as List<dynamic>)
          LinkedAccount.fromJson(item as Map<String, dynamic>),
      ];
}
