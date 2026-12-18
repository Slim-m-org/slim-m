// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A module's web app and the one-use session that opens it (decision 0149).
library;

/// One web app on offer in a channel, with how many are playing it now.
class WebApp {
  const WebApp({
    required this.moduleId,
    required this.title,
    required this.maxPlayers,
    required this.playing,
    this.players = const [],
    this.startedAtMs,
    this.lastEndedAtMs,
  });

  final String moduleId;
  final String title;
  final int maxPlayers;
  final int playing;

  /// User ids connected now, at most [maxPlayers].
  final List<String> players;

  /// When the current or most recent session began, in Unix ms.
  final int? startedAtMs;

  /// When the room last emptied after a session, in Unix ms; null while live or never played.
  final int? lastEndedAtMs;

  /// A list entry, or `null` when it is not one.
  static WebApp? tryParse(Object? json) {
    if (json is! Map) return null;
    final moduleId = json['module_id'];
    final title = json['title'];
    if (moduleId is! String || title is! String) return null;
    final max = json['max_players'];
    final playing = json['playing'];
    return WebApp(
      moduleId: moduleId,
      title: title,
      maxPlayers: max is int ? max : 16,
      playing: playing is int && playing >= 0 ? playing : 0,
      players: [
        if (json['players'] case final List<Object?> ids)
          for (final id in ids)
            if (id is String) id,
      ],
      startedAtMs: json['started_at'] is int ? json['started_at'] as int : null,
      lastEndedAtMs:
          json['last_ended_at'] is int ? json['last_ended_at'] as int : null,
    );
  }

  /// The `apps` of `GET /channels/{id}/web-apps`, skipping entries that are not apps.
  static List<WebApp> listFrom(Object? json) {
    final apps = json is Map ? json['apps'] : null;
    if (apps is! List) return const [];
    return [for (final entry in apps) tryParse(entry)].nonNulls.toList();
  }
}

/// The answer to opening a web app: where its page and socket are, and the
/// ticket the page trades for its place in the room. The ticket is a secret.
class WebAppSession {
  const WebAppSession({
    required this.pagePath,
    required this.socketPath,
    required this.ticket,
    required this.expiresAtMs,
  });

  final String pagePath;
  final String socketPath;
  final String ticket;
  final int expiresAtMs;

  /// The session, or `null` when a field is missing or of the wrong type.
  static WebAppSession? tryParse(Object? json) {
    if (json is! Map) return null;
    final page = json['page_path'];
    final socket = json['socket_path'];
    final ticket = json['ticket'];
    final expires = json['expires_at_ms'];
    if (page is! String || socket is! String || ticket is! String) return null;
    if (page.isEmpty || ticket.isEmpty) return null;
    return WebAppSession(
      pagePath: page,
      socketPath: socket,
      ticket: ticket,
      expiresAtMs: expires is int ? expires : 0,
    );
  }

  @override
  String toString() => 'WebAppSession($pagePath)';
}
