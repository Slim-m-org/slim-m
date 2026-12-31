// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What whoever hosts this Space does for its owner: copying a Discord server
/// with their own bot, and the way back in after a lost password.
library;

T? _named<T extends Enum>(List<T> values, Object? word, String Function(T) of) {
  for (final value in values) {
    if (of(value) == word) return value;
  }
  return null;
}

T? _read<T>(Object? json, T? Function(Map<String, dynamic>) read) =>
    json is Map<String, dynamic> ? read(json) : null;

/// Where the Discord server that the host's bot copies is.
enum HostMoveState {
  /// For its owner to agree.
  asked,

  /// They said no, and the bot left.
  refused,

  /// They agreed, and nothing is copied yet.
  chosen,
  copying,
  paused,
  done,
  stopped;

  /// Whether the copy itself tells how it goes from here on.
  bool get hasBegun => index >= copying.index;
}

/// What stands in the way of a copy.
enum HostTrouble {
  botGone('bot_gone'),
  noRights('no_rights'),
  ownerChanged('owner_changed'),
  away('gate_away'),
  diskFull('disk_full'),
  emptied('emptied'),
  other('server_problem');

  const HostTrouble(this.word);

  final String word;

  static HostTrouble? parse(Object? word) => word == null
      ? null
      : _named(values, word, (trouble) => trouble.word) ?? other;
}

/// What the host counted on Discord; a number is null while it is not known.
class HostCounts {
  const HostCounts({
    this.messages,
    this.channels,
    this.hiddenChannels,
    this.people,
    this.fileBytes,
    this.seconds,
  });

  factory HostCounts.fromJson(Map<String, dynamic> json) => HostCounts(
        messages: json['messages'] as int?,
        channels: json['channels'] as int?,
        hiddenChannels: json['hidden_channels'] as int?,
        people: json['people'] as int?,
        fileBytes: json['file_bytes'] as int?,
        seconds: json['seconds'] as int?,
      );

  final int? messages;
  final int? channels;

  /// Channels the bot cannot see.
  final int? hiddenChannels;
  final int? people;
  final int? fileBytes;

  /// How long the copy will take, about.
  final int? seconds;
}

class HostMove {
  const HostMove({
    required this.state,
    required this.server,
    this.counts,
    this.freeBytes,
    this.trouble,
    this.leftAt,
    this.canOptimizeFiles = false,
  });

  /// Null for a state this version does not know.
  static HostMove? fromJson(Map<String, dynamic> json) {
    final state = _named(HostMoveState.values, json['state'], (s) => s.name);
    if (state == null) return null;
    return HostMove(
      state: state,
      server: json['server'] as String,
      counts: _read(json['counts'], HostCounts.fromJson),
      freeBytes: json['free_bytes'] as int?,
      trouble: HostTrouble.parse(json['trouble']),
      leftAt: json['left_at'] as int?,
      canOptimizeFiles: json['can_optimize_files'] as bool? ?? false,
    );
  }

  final HostMoveState state;
  final String server;

  /// Null while the host still counts.
  final HostCounts? counts;
  final int? freeBytes;
  final HostTrouble? trouble;

  /// When the bot left the Discord server, unix milliseconds.
  final int? leftAt;

  /// Whether the start may ask to compress; false from an older host or server.
  final bool canOptimizeFiles;

  /// Whether the files on Discord are more than there is room for here.
  bool get hasTooManyFiles =>
      (counts?.fileBytes ?? 0) > (freeBytes ?? double.infinity);
}

/// Whether the host knows which Discord servers the owner has.
enum HostServersKnown { no, looking, away, yes }

class HostServer {
  const HostServer({
    required this.guild,
    required this.name,
    required this.isTheirs,
    this.takenBy,
  });

  factory HostServer.fromJson(Map<String, dynamic> json) => HostServer(
        guild: json['guild'] as String,
        name: json['name'] as String,
        isTheirs: json['is_theirs'] as bool,
        takenBy: json['taken_by'] as String?,
      );

  final String guild;
  final String name;

  /// Whether who came back from Discord owns it.
  final bool isTheirs;

  /// The other Space it is copied into.
  final String? takenBy;
}

/// The link with which the owner of a Discord server agrees.
class HostAsk {
  const HostAsk({required this.url, required this.until, this.server});

  factory HostAsk.fromJson(Map<String, dynamic> json) => HostAsk(
        url: json['url'] as String,
        until: json['until'] as int,
        server: json['server'] as String?,
      );

  final String url;
  final int until;

  /// Null while the link is for whichever server its owner picks.
  final String? server;
}

/// What the owner went to Discord for.
enum HostTripFor {
  bring('bring'),
  wayBack('way_back'),
  post('post');

  const HostTripFor(this.word);

  final String word;
}

/// How the way to Discord ended.
enum HostTripEnd {
  ok('ok'),
  turnedBack('turned_back'),
  noServer('no_server'),
  noRights('no_rights'),
  needsOwner('needs_owner'),
  taken('taken'),
  tooLate('too_late'),
  discordAway('discord_away');

  const HostTripEnd(this.word);

  final String word;
}

typedef HostTrip = ({HostTripFor purpose, HostTripEnd end});

/// The Discord account that opens this Space after a lost password.
typedef HostWayBack = ({int since, bool opensPage});

/// The message to the group on Discord.
typedef HostPost = ({String state, String? url});

/// Words of [Host.notes].
abstract final class HostNote {
  static const closing = 'closing';
  static const packReady = 'pack_ready';
  static const readOnly = 'read_only';
  static const domainTrouble = 'domain_trouble';

  /// The host turned the owner's second step off not long ago.
  static const secondStepOff = 'second_step_off';
}

/// Somebody asks for a new password as the owner; from [openAt] on it goes on
/// without an answer.
typedef HostReset = ({int askedAt, int openAt});

/// A page of the host, to be opened in a browser at once.
typedef HostPage = ({String url, int? seconds});

/// Which files a copy brings.
enum HostFiles { all, newest, none }

class Host {
  const Host({
    this.botName,
    this.isBotOffered = false,
    this.move,
    this.known = HostServersKnown.no,
    this.servers = const [],
    this.ask,
    this.trip,
    this.cameAs,
    this.cameWhich,
    this.wayBack,
    this.post,
    this.notes = const [],
    this.reset,
    this.isAway = false,
  });

  factory Host.fromJson(Map<String, dynamic> json) {
    final bot = json['bot'] as Map<String, dynamic>?;
    final servers = json['servers'] as Map<String, dynamic>?;
    return Host(
      botName: bot?['name'] as String?,
      isBotOffered: bot?['is_offered'] as bool? ?? false,
      move: _read(json['move'], HostMove.fromJson),
      known: _named(
            HostServersKnown.values,
            servers?['known'],
            (known) => known.name,
          ) ??
          HostServersKnown.no,
      servers: [
        for (final server in servers?['list'] as List<dynamic>? ?? const [])
          HostServer.fromJson(server as Map<String, dynamic>),
      ],
      ask: _read(json['ask'], HostAsk.fromJson),
      trip: _read(json['trip'], _trip),
      cameAs: _read(json['came'], (came) => came['name'] as String?),
      cameWhich: _read(json['came'], (came) => came['which'] as String?),
      wayBack: _read(
        json['way_back'],
        (way) => (
          since: way['since'] as int,
          opensPage: way['opens_page'] as bool,
        ),
      ),
      post: _read(
        json['post'],
        (post) => (state: post['state'] as String, url: post['url'] as String?),
      ),
      notes: [
        for (final note in json['notes'] as List<dynamic>? ?? const [])
          note as String,
      ],
      reset: _read(
        json['reset'],
        (reset) => (
          askedAt: reset['asked_at'] as int,
          openAt: reset['open_at'] as int,
        ),
      ),
      isAway: json['is_away'] as bool? ?? false,
    );
  }

  /// Null for a purpose or an end this version does not know.
  static HostTrip? _trip(Map<String, dynamic> json) {
    final purpose = _named(HostTripFor.values, json['for'], (it) => it.word);
    final end = _named(HostTripEnd.values, json['said'], (it) => it.word);
    if (purpose == null || end == null) return null;
    return (purpose: purpose, end: end);
  }

  /// The host's own bot, as it is called on Discord.
  final String? botName;

  /// Whether a new copy can begin with it.
  final bool isBotOffered;
  final HostMove? move;
  final HostServersKnown known;
  final List<HostServer> servers;
  final HostAsk? ask;

  /// How the last way to Discord ended, for a few minutes.
  final HostTrip? trip;

  /// Who came back from Discord and is not yet said to be the owner.
  final String? cameAs;

  /// Names that one to the host, in the answer.
  final String? cameWhich;
  final HostWayBack? wayBack;
  final HostPost? post;

  /// Words the owner has to know, see [HostNote]; pass over unknown ones.
  final List<String> notes;
  final HostReset? reset;

  /// The host did not answer, so all but [reset] and [notes] is unknown.
  final bool isAway;

  /// What was last known, while the host does not answer; [reset] and [notes]
  /// come from the Space itself.
  Host orLastKnown(Host? last) => !isAway || last == null
      ? this
      : Host(
          botName: last.botName,
          isBotOffered: last.isBotOffered,
          move: last.move,
          known: last.known,
          servers: last.servers,
          ask: last.ask,
          trip: last.trip,
          cameAs: last.cameAs,
          cameWhich: last.cameWhich,
          wayBack: last.wayBack,
          post: last.post,
          notes: notes,
          reset: reset,
          isAway: true,
        );
}
