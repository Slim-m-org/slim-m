// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Presence: what a caller may be told about another user, and the caller's
/// own visibility preference.
///
/// Split out of models.dart purely to stay under this repo's line budget; see
/// that file for how the pieces are recombined into one import.
library;

/// What a caller may be told about another user's live presence. Never
/// `hidden`: a user who chose that reads as [offline] to everyone but
/// themselves, and their true state when they ask about their own id.
enum PresenceState {
  online,
  away,
  dnd,
  offline;

  /// An unrecognised value reads as [offline]: the same reading a caller
  /// already gets for someone who chose to appear hidden, so a server
  /// growing this enum can never make an unfamiliar status read as more
  /// present, or more distinctive, than the one state this client is already
  /// built to under-report.
  static PresenceState parse(String value) => switch (value) {
        'online' => PresenceState.online,
        'away' => PresenceState.away,
        'dnd' => PresenceState.dnd,
        _ => PresenceState.offline,
      };
}

/// A kind of client a member is connected from, as the server classifies the
/// device each live socket signed in on.
enum PresenceDevice {
  mobile,
  desktop,
  web,
  unknown;

  /// A kind this client does not know reads as [unknown], which is never
  /// [mobile]: a newer server's new kind must not look like a phone.
  static PresenceDevice parse(Object? value) =>
      PresenceDevice.values.where((d) => d.name == value).firstOrNull ??
      PresenceDevice.unknown;

  /// The kinds in a frame's or response's `devices` list; empty when absent.
  static Set<PresenceDevice> parseAll(Object? json) => json is List<dynamic>
      ? {for (final value in json) PresenceDevice.parse(value)}
      : const {};
}

/// The caller's own visibility preference. [hidden] is the appear-offline
/// choice: the caller's own client still sees their true state; everyone
/// else sees [PresenceState.offline].
enum PresenceVisibility {
  online,
  away,
  dnd,
  hidden;

  String get wire => name;

  /// An unrecognised value reads as [hidden]. This is the caller's own
  /// choice echoed back, and defaulting toward a more public state on a
  /// value this client cannot decode risks telling someone they are visible
  /// when they are not - the one misreading this app must never produce.
  static PresenceVisibility parse(String value) => switch (value) {
        'online' => PresenceVisibility.online,
        'away' => PresenceVisibility.away,
        'dnd' => PresenceVisibility.dnd,
        _ => PresenceVisibility.hidden,
      };
}

/// What kind of thing a member is sharing.
enum ActivityKind {
  listening,
  playing;

  String get wire => name;

  /// Null for a kind this client does not know, so the activity is dropped
  /// rather than shown as something it is not.
  static ActivityKind? tryParse(Object? value) => switch (value) {
        'listening' => ActivityKind.listening,
        'playing' => ActivityKind.playing,
        _ => null,
      };
}

const _artPrefix = 'https://i.scdn.co/image/';
const _artIdLength = 40;

/// True only for a Spotify cover URL of the exact shape the server accepts
/// (decision 0056). Checked again before drawing, so a server that widened
/// the rule still could not make this client fetch another host.
bool isAllowedArtUrl(String url) {
  if (!url.startsWith(_artPrefix)) return false;
  final id = url.substring(_artPrefix.length);
  return id.length == _artIdLength && RegExp(r'^[0-9a-f]+$').hasMatch(id);
}

/// True only for an https image path on a Steam CDN host (decision 0115), the
/// shape the server accepts; checked again before drawing.
bool isAllowedSteamArtUrl(String url) {
  if (!url.startsWith('https://') ||
      url.contains('..') ||
      RegExp(r'[?#@\\%]').hasMatch(url)) {
    return false;
  }
  final uri = Uri.tryParse(url);
  if (uri == null || uri.hasPort || uri.userInfo.isNotEmpty) return false;
  final host = uri.host;
  const suffix = '.steamstatic.com';
  return host.length > suffix.length &&
      host.endsWith(suffix) &&
      RegExp(r'^[a-z0-9.-]+$').hasMatch(host) &&
      RegExp(r'^/[A-Za-z0-9/_.-]+$').hasMatch(uri.path);
}

/// A track's position at a moment, from which a viewer extrapolates.
class ActivityProgress {
  const ActivityProgress({
    required this.positionMs,
    required this.durationMs,
    required this.sampledAtMs,
  });

  final int positionMs;
  final int durationMs;

  /// Epoch milliseconds [positionMs] was read.
  final int sampledAtMs;

  /// Null unless all three fields are present and sensible.
  static ActivityProgress? tryFromJson(Map<String, dynamic> json) {
    final position = json['position_ms'];
    final duration = json['duration_ms'];
    final at = json['position_at'];
    if (position is! int || duration is! int || at is! int) return null;
    if (duration <= 0 || position < 0 || position > duration) return null;
    return ActivityProgress(
      positionMs: position,
      durationMs: duration,
      sampledAtMs: at,
    );
  }

  /// Where playback has reached at [nowMs], held at the end of the track.
  int positionAt(int nowMs) {
    final elapsed = nowMs - sampledAtMs;
    return (positionMs + (elapsed < 0 ? 0 : elapsed)).clamp(0, durationMs);
  }

  @override
  bool operator ==(Object other) =>
      other is ActivityProgress &&
      other.positionMs == positionMs &&
      other.durationMs == durationMs &&
      other.sampledAtMs == sampledAtMs;

  @override
  int get hashCode => Object.hash(positionMs, durationMs, sampledAtMs);
}

/// What a member is listening to or playing. Ephemeral: the server holds it
/// only for as long as their socket is open and tells only those who may see
/// their presence.
class PresenceActivity {
  const PresenceActivity({
    required this.kind,
    required this.title,
    this.subtitle,
    this.startedAt,
    this.source,
    String? artUrl,
    this.progress,
    this.steamAppId,
  }) : _artUrl = artUrl;

  /// The most characters the server accepts in [title] or [subtitle].
  static const maxTextChars = 128;

  /// The most characters the server accepts in [source].
  static const maxSourceChars = 32;

  final ActivityKind kind;
  final String title;
  final String? subtitle;

  /// Epoch milliseconds the activity began, when the source knows.
  final int? startedAt;

  /// Which player reported it ("Spotify", "Firefox"), when it said.
  final String? source;

  final String? _artUrl;

  /// Where the track was when sampled, for a progress bar; null when unknown.
  final ActivityProgress? progress;

  /// The Steam app being played, when the server read it from Steam; it
  /// makes the Play button (`steam://run/<id>`). Never sent by this client.
  final int? steamAppId;

  /// Spotify cover or Steam header art; null for anything the server would
  /// refuse.
  String? get artUrl {
    final url = _artUrl;
    if (url == null) return null;
    return isAllowedArtUrl(url) || isAllowedSteamArtUrl(url) ? url : null;
  }

  /// Null when [json] is absent or unreadable.
  static PresenceActivity? tryFromJson(Object? json) {
    if (json is! Map<String, dynamic>) return null;
    final kind = ActivityKind.tryParse(json['type']);
    final title = json['title'];
    if (kind == null || title is! String || title.isEmpty) return null;
    final subtitle = json['subtitle'];
    final startedAt = json['started_at'];
    final source = json['source'];
    final artUrl = json['art_url'];
    final progress = ActivityProgress.tryFromJson(json);
    final steamAppId = json['steam_app_id'];
    return PresenceActivity(
      kind: kind,
      title: title,
      subtitle: subtitle is String && subtitle.isNotEmpty ? subtitle : null,
      startedAt: startedAt is int ? startedAt : null,
      source: source is String && source.isNotEmpty ? source : null,
      artUrl: artUrl is String ? artUrl : null,
      progress: progress,
      steamAppId: steamAppId is int && steamAppId > 0 ? steamAppId : null,
    );
  }

  /// Everything a presence payload says: `activities` when the server sends
  /// it, else the single `activity` an older server sends.
  static List<PresenceActivity> listFromJson(Object? activities, Object? one) {
    if (activities is List) {
      return [
        for (final entry in activities)
          if (tryFromJson(entry) case final activity?) activity,
      ];
    }
    final single = tryFromJson(one);
    return single == null ? const [] : [single];
  }

  Map<String, dynamic> toJson() => {
        'type': kind.wire,
        'title': title,
        if (subtitle != null) 'subtitle': subtitle,
        if (startedAt != null) 'started_at': startedAt,
        if (source != null) 'source': source,
        if (artUrl != null) 'art_url': artUrl,
        if (progress != null) 'position_ms': progress!.positionMs,
        if (progress != null) 'duration_ms': progress!.durationMs,
        if (progress != null) 'position_at': progress!.sampledAtMs,
      };

  @override
  bool operator ==(Object other) =>
      other is PresenceActivity &&
      other.kind == kind &&
      other.title == title &&
      other.subtitle == subtitle &&
      other.startedAt == startedAt &&
      other.source == source &&
      other.artUrl == artUrl &&
      other.progress == progress &&
      other.steamAppId == steamAppId;

  @override
  int get hashCode => Object.hash(
        kind,
        title,
        subtitle,
        startedAt,
        source,
        artUrl,
        progress,
        steamAppId,
      );
}

/// One user's presence, as told to the asking caller.
class PresenceStatus {
  const PresenceStatus({
    required this.userId,
    required this.status,
    PresenceActivity? activity,
    List<PresenceActivity> activities = const [],
    this.devices = const {},
    this.elsewhere = false,
  })  : _activity = activity,
        _activities = activities;

  final String userId;
  final PresenceState status;
  final PresenceActivity? _activity;
  final List<PresenceActivity> _activities;

  /// Everything they are doing, the game first and then the track.
  List<PresenceActivity> get activities =>
      _activities.isNotEmpty || _activity == null ? _activities : [_activity];

  /// The first of [activities], for callers that show only one.
  PresenceActivity? get activity => activities.firstOrNull;

  /// The kinds of client the member is connected from. Empty when offline or
  /// hidden from this caller, and from a server too old to say.
  final Set<PresenceDevice> devices;

  /// Online, with another Space on their screen; false from a server or a client that does not say.
  final bool elsewhere;

  factory PresenceStatus.fromJson(Map<String, dynamic> json) => PresenceStatus(
        userId: json['user_id'] as String,
        status: PresenceState.parse(json['status'] as String),
        activities: PresenceActivity.listFromJson(
          json['activities'],
          json['activity'],
        ),
        devices: PresenceDevice.parseAll(json['devices']),
        elsewhere: json['elsewhere'] == true,
      );
}

/// One person shown as having a board open, and since when (ms since epoch).
class CanvasViewer {
  const CanvasViewer({required this.userId, required this.since});

  factory CanvasViewer.fromJson(Map<String, dynamic> json) => CanvasViewer(
        userId: json['user_id'] as String,
        since: (json['since'] as num).toInt(),
      );

  final String userId;
  final int since;
}

/// The people shown on one open board, earliest arrival first.
class CanvasBoardViewers {
  const CanvasBoardViewers({required this.channelId, required this.viewers});

  factory CanvasBoardViewers.fromJson(Map<String, dynamic> json) =>
      CanvasBoardViewers(
        channelId: json['channel_id'] as String,
        viewers: (json['viewers'] as List<dynamic>)
            .map((v) => CanvasViewer.fromJson(v as Map<String, dynamic>))
            .toList(growable: false),
      );

  final String channelId;
  final List<CanvasViewer> viewers;
}

/// A recorded presence heartbeat: how long it holds the caller present, and until when.
class PresenceHeartbeat {
  const PresenceHeartbeat({required this.ttlSeconds, required this.expiresAt});

  factory PresenceHeartbeat.fromJson(Map<String, dynamic> json) =>
      PresenceHeartbeat(
        ttlSeconds: json['ttl_seconds'] as int,
        expiresAt: DateTime.fromMillisecondsSinceEpoch(
          json['expires_at'] as int,
          isUtc: true,
        ),
      );

  final int ttlSeconds;
  final DateTime expiresAt;
}
