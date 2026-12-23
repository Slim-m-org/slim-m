// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
library;

import 'client.dart';
import 'client_transport.dart';
import 'models.dart';

/// Copying a Discord server into the Space, for administrators. No live event
/// tells how it goes on, so ask [getDiscordImport] again.
extension SlimmApiDiscordImport on SlimmApi {
  Future<DiscordImport> _import(
    String method,
    String path, [
    Map<String, dynamic>? body,
  ]) async {
    final json = await send(method, path, body: body);
    return DiscordImport.fromJson(json as Map<String, dynamic>);
  }

  Future<DiscordImportOverview> getDiscordImport() async {
    final json = await send('GET', '/discord-import');
    return DiscordImportOverview.fromJson(json as Map<String, dynamic>);
  }

  /// Hands over the bot's [token], which no answer returns.
  Future<DiscordImport> beginDiscordImport({
    required String token,
    String? guildId,
  }) =>
      _import('POST', '/discord-import', {
        'token': token,
        if (guildId != null) 'guild_id': guildId,
      });

  /// Ends the copy; what is here already stays.
  Future<DiscordImport> cancelDiscordImport() async {
    final json = await send('DELETE', '/discord-import');
    return DiscordImport.fromJson(json as Map<String, dynamic>);
  }

  Future<DiscordImport> renewDiscordImportCode() =>
      _import('POST', '/discord-import/code');

  Future<List<DiscordImportChannel>> listDiscordImportChannels() async {
    final json = await send('GET', '/discord-import/channels');
    return (json as List<dynamic>)
        .map((c) => DiscordImportChannel.fromJson(c as Map<String, dynamic>))
        .toList(growable: false);
  }

  /// Starts with [options]; without them a paused copy goes on.
  Future<DiscordImport> startDiscordImport([DiscordImportOptions? options]) =>
      _import('POST', '/discord-import/start', {
        if (options != null) 'options': options.toJson(),
      });

  Future<DiscordImport> pauseDiscordImport() =>
      _import('POST', '/discord-import/pause');

  /// Takes the last copy out again; [guildName] is what the person typed.
  Future<void> removeDiscordImport(String guildName) => send(
        'POST',
        '/discord-import/removal',
        body: {'guild_name': guildName},
        expectNoContent: true,
      );

  /// Whether copied people go by their names and pictures.
  Future<void> setDiscordImportNames({required bool shown}) => send(
        'PUT',
        '/discord-import/names',
        body: {'shown': shown},
        expectNoContent: true,
      );

  /// Deletes a copied person and all they wrote, for good.
  Future<void> eraseDiscordImportPerson(String userId) => send(
        'DELETE',
        '/discord-import/people/$userId',
        expectNoContent: true,
      );
}
