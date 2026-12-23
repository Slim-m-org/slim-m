// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
library;

import 'models.dart';
import 'client.dart';
import 'client_transport.dart';

/// Copying a Discord server into the space, for administrators
/// (`docs/discord-compat/import-screens.md`). While it runs, poll
/// [getDiscordImport].
extension SlimmApiDiscordImport on SlimmApi {
  Future<DiscordImportOverview> getDiscordImport() async {
    final json = await send('GET', '/discord-import');
    return DiscordImportOverview.fromJson(json as Map<String, dynamic>);
  }

  /// Takes in the bot's [token], which no answer ever shows again.
  Future<DiscordImport> beginDiscordImport({
    required String token,
    String? guildId,
  }) async {
    final json = await send(
      'POST',
      '/discord-import',
      body: {'token': token, if (guildId != null) 'guild_id': guildId},
    );
    return DiscordImport.fromJson(json as Map<String, dynamic>);
  }

  /// Another token of the same bot, after Discord refused the last one. What
  /// was going on goes on.
  Future<DiscordImport> replaceDiscordImportToken(String token) async {
    final json = await send(
      'POST',
      '/discord-import/token',
      body: {'token': token},
    );
    return DiscordImport.fromJson(json as Map<String, dynamic>);
  }

  /// People copied from Discord whose account nobody has claimed, by a part of
  /// their name; none while their names are hidden. [peopleOnly] leaves out bots.
  Future<List<UserProfile>> listImportedPeople({
    String query = '',
    int? limit,
    bool peopleOnly = false,
  }) async {
    final json = await send(
      'GET',
      '/imported-people',
      query: {
        // The server refuses more, and nobody is called more.
        if (query.isNotEmpty) 'q': String.fromCharCodes(query.runes.take(100)),
        if (limit != null) 'limit': '$limit',
        if (peopleOnly) 'people_only': 'true',
      },
    );
    return [
      for (final person in json as List<dynamic>)
        UserProfile.fromJson(person as Map<String, dynamic>),
    ];
  }

  /// Stops for good; what is copied stays.
  Future<DiscordImport> cancelDiscordImport() async {
    final json = await send('DELETE', '/discord-import');
    return DiscordImport.fromJson(json as Map<String, dynamic>);
  }

  Future<DiscordImport> renewDiscordImportCode() async {
    final json = await send('POST', '/discord-import/code');
    return DiscordImport.fromJson(json as Map<String, dynamic>);
  }

  Future<List<DiscordImportChannel>> listDiscordImportChannels() async {
    final json = await send('GET', '/discord-import/channels');
    return [
      for (final c in json as List<dynamic>)
        DiscordImportChannel.fromJson(c as Map<String, dynamic>),
    ];
  }

  /// Begins with [options], or goes on with a paused copy when they are null.
  Future<DiscordImport> startDiscordImport([
    DiscordImportOptions? options,
  ]) async {
    final json = await send(
      'POST',
      '/discord-import/start',
      body: {if (options != null) 'options': options.toJson()},
    );
    return DiscordImport.fromJson(json as Map<String, dynamic>);
  }

  Future<DiscordImport> pauseDiscordImport() async {
    final json = await send('POST', '/discord-import/pause');
    return DiscordImport.fromJson(json as Map<String, dynamic>);
  }

  /// Takes the last copied server out again, after its name was typed. What
  /// members wrote or claimed stays; [getDiscordImport] says how far it is.
  Future<void> removeDiscordImport(String guildName) => send(
        'POST',
        '/discord-import/removal',
        body: {'guild_name': guildName},
        expectNoContent: true,
      );

  /// Deletes what was copied from a channel in [DiscordImportOverview.gone], or keeps
  /// it for good. A [ConflictException] when [question] is not the open one any more.
  Future<void> answerDiscordImportGone(
    String channelId, {
    required int question,
    required bool delete,
  }) =>
      send(
        'POST',
        '/discord-import/gone/$channelId',
        body: {'question': question, 'delete': delete},
        expectNoContent: true,
      );

  /// Shows or hides the names and pictures of people who have no account here.
  Future<void> setDiscordImportNames({required bool shown}) => send(
        'PUT',
        '/discord-import/names',
        body: {'shown': shown},
        expectNoContent: true,
      );

  /// Removes a person from Discord and everything copied from them.
  Future<void> eraseDiscordImportPerson(String userId) => send(
        'DELETE',
        '/discord-import/people/$userId',
        expectNoContent: true,
      );
}
