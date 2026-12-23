// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Copying a Discord server into the Space, as
/// docs/discord-compat/import-screens.md describes it.
library;

/// Where a copy stands. A state this client does not know reads as [failed],
/// which leaves a way to begin again.
enum DiscordImportState {
  waiting,
  ready,
  running,
  paused,
  done,
  cancelled,
  failed;

  bool get isOver => index >= done.index;
}

/// How hard the end of a copy looks for messages it missed.
enum DiscordImportCheck { counts, full, off }

T? _maybe<T>(Object? json, T Function(Map<String, dynamic> json) read) =>
    json == null ? null : read(json as Map<String, dynamic>);

class DiscordImportOverview {
  const DiscordImportOverview({
    required this.namesShown,
    this.import,
    this.heldBack = const {},
    this.removal,
  });

  /// Whether copied people go by their own names and pictures.
  final bool namesShown;

  /// The copy that goes on, else the last one.
  final DiscordImport? import;

  /// By member, the roles from Discord an administrator still has to give.
  final Map<String, List<String>> heldBack;
  final DiscordImportRemoval? removal;

  factory DiscordImportOverview.fromJson(Map<String, dynamic> json) =>
      DiscordImportOverview(
        namesShown: json['names_shown'] as bool,
        import: _maybe(json['import'], DiscordImport.fromJson),
        heldBack: {
          for (final h in (json['held_back'] as List? ?? const [])
              .cast<Map<String, dynamic>>())
            h['user_id'] as String: (h['role_ids'] as List).cast<String>(),
        },
        removal: _maybe(json['removal'], DiscordImportRemoval.fromJson),
      );
}

/// A copied server being taken out again; the counts grow until [finishedAt].
class DiscordImportRemoval {
  const DiscordImportRemoval({
    required this.guildName,
    required this.startedAt,
    required this.messages,
    required this.channels,
    required this.roles,
    required this.emoji,
    required this.people,
    required this.channelsKept,
    required this.rolesKept,
    required this.kept,
    this.finishedAt,
  });

  final String guildName;
  final int startedAt;
  final int? finishedAt;
  final int messages;
  final int channels;
  final int roles;
  final int emoji;
  final int people;
  final int channelsKept;
  final int rolesKept;

  /// The first of the kept names, each with its `#` or `@`.
  final List<String> kept;

  factory DiscordImportRemoval.fromJson(Map<String, dynamic> json) =>
      DiscordImportRemoval(
        guildName: json['guild_name'] as String,
        startedAt: json['started_at'] as int,
        finishedAt: json['finished_at'] as int?,
        messages: json['messages'] as int,
        channels: json['channels'] as int,
        roles: json['roles'] as int,
        emoji: json['emoji'] as int,
        people: json['people'] as int,
        channelsKept: json['channels_kept'] as int,
        rolesKept: json['roles_kept'] as int,
        kept: (json['kept'] as List).cast<String>(),
      );
}

class DiscordImport {
  const DiscordImport({
    required this.id,
    required this.state,
    required this.phase,
    required this.botName,
    required this.space,
    this.spaceConfirmed = false,
    required this.options,
    required this.progress,
    required this.createdAt,
    this.guildId,
    this.guildName,
    this.code,
    this.codeSecondsLeft,
    this.problem,
    this.report,
    this.finishedAt,
  });

  final String id;
  final DiscordImportState state;

  /// agreement, structure, people, history or finishing.
  final String phase;
  final String botName;

  /// The address the owner on Discord is told everything goes to.
  final String space;

  /// Whether whoever runs this server set [space]; else the owner is warned.
  final bool spaceConfirmed;
  final DiscordImportOptions options;
  final DiscordImportProgress progress;
  final int createdAt;
  final String? guildId;
  final String? guildName;

  /// Typed after `/move` by the owner on Discord.
  final String? code;
  final int? codeSecondsLeft;

  /// Why it stands still or failed, in words for the person.
  final String? problem;
  final DiscordImportReport? report;
  final int? finishedAt;

  factory DiscordImport.fromJson(Map<String, dynamic> json) => DiscordImport(
        id: json['id'] as String,
        state: DiscordImportState.values.asNameMap()[json['state']] ??
            DiscordImportState.failed,
        phase: json['phase'] as String,
        botName: json['bot_name'] as String,
        space: json['space'] as String,
        spaceConfirmed: json['space_confirmed'] as bool? ?? false,
        options: DiscordImportOptions.fromJson(
            json['options'] as Map<String, dynamic>),
        progress: DiscordImportProgress.fromJson(
            json['progress'] as Map<String, dynamic>),
        createdAt: json['created_at'] as int,
        guildId: json['guild_id'] as String?,
        guildName: json['guild_name'] as String?,
        code: json['code'] as String?,
        codeSecondsLeft: json['code_seconds_left'] as int?,
        problem: json['problem'] as String?,
        report: _maybe(json['report'], DiscordImportReport.fromJson),
        finishedAt: json['finished_at'] as int?,
      );
}

class DiscordImportOptions {
  const DiscordImportOptions({
    this.channels,
    this.identity = true,
    this.privateThreads = true,
    this.files = true,
    this.avatars = true,
    this.everyoneRights = false,
    this.check = DiscordImportCheck.counts,
  });

  /// Discord's ids of the chosen channels; null is all of them.
  final List<String>? channels;

  /// Take the server's name and picture for the Space.
  final bool identity;
  final bool privateThreads;
  final bool files;
  final bool avatars;

  /// Give everyone their Discord rights although the Space is in use.
  final bool everyoneRights;
  final DiscordImportCheck check;

  factory DiscordImportOptions.fromJson(Map<String, dynamic> json) =>
      DiscordImportOptions(
        channels: (json['channels'] as List?)?.cast<String>(),
        identity: json['identity'] as bool? ?? true,
        privateThreads: json['private_threads'] as bool? ?? true,
        files: json['files'] as bool? ?? true,
        avatars: json['avatars'] as bool? ?? true,
        everyoneRights: json['everyone_rights'] as bool? ?? false,
        check: DiscordImportCheck.values.asNameMap()[json['check']] ??
            DiscordImportCheck.counts,
      );

  Map<String, Object?> toJson() => {
        if (channels != null) 'channels': channels,
        'identity': identity,
        'private_threads': privateThreads,
        'files': files,
        'avatars': avatars,
        'everyone_rights': everyoneRights,
        'check': check.name,
      };
}

class DiscordImportProgress {
  const DiscordImportProgress({
    required this.channels,
    required this.channelsDone,
    required this.messages,
    required this.messagesExpected,
    required this.filesWaiting,
    required this.filesFailed,
    this.secondsLeft,
  });

  final int channels;
  final int channelsDone;
  final int messages;

  /// Discord's own count, which can be a little off either way.
  final int messagesExpected;
  final int filesWaiting;
  final int filesFailed;

  /// Null until there is a speed to reckon with.
  final int? secondsLeft;

  factory DiscordImportProgress.fromJson(Map<String, dynamic> json) =>
      DiscordImportProgress(
        channels: json['channels'] as int,
        channelsDone: json['channels_done'] as int,
        messages: json['messages'] as int,
        messagesExpected: json['messages_expected'] as int,
        filesWaiting: json['files_waiting'] as int,
        filesFailed: json['files_failed'] as int,
        secondsLeft: json['seconds_left'] as int?,
      );
}

class DiscordImportReport {
  const DiscordImportReport({
    required this.channels,
    required this.messages,
    required this.people,
    required this.seconds,
    required this.differences,
  });

  final int channels;
  final int messages;
  final int people;
  final int seconds;
  final List<DiscordImportDifference> differences;

  factory DiscordImportReport.fromJson(Map<String, dynamic> json) =>
      DiscordImportReport(
        channels: json['channels'] as int,
        messages: json['messages'] as int,
        people: json['people'] as int,
        seconds: json['seconds'] as int,
        differences: [
          for (final d
              in (json['differences'] as List).cast<Map<String, dynamic>>())
            DiscordImportDifference.fromJson(d),
        ],
      );
}

/// One thing that is not here as it was on Discord.
class DiscordImportDifference {
  const DiscordImportDifference({
    required this.kind,
    required this.subject,
    required this.detail,
    required this.count,
  });

  /// `file_missing` and the like; the list may grow.
  final String kind;
  final String subject;
  final String detail;
  final int count;

  factory DiscordImportDifference.fromJson(Map<String, dynamic> json) =>
      DiscordImportDifference(
        kind: json['kind'] as String,
        subject: json['subject'] as String,
        detail: json['detail'] as String,
        count: json['count'] as int,
      );
}

/// A channel on Discord that can be chosen.
class DiscordImportChannel {
  const DiscordImportChannel({
    required this.id,
    required this.name,
    required this.kind,
    this.category,
    this.messages,
    this.historyHidden = false,
  });

  final String id;
  final String name;

  /// text, voice or forum.
  final String kind;
  final String? category;

  /// Null where Discord did not count it in time.
  final int? messages;

  /// Somebody on Discord sees the channel but not its past, so only
  /// administrators see the copy until one opens it.
  final bool historyHidden;

  factory DiscordImportChannel.fromJson(Map<String, dynamic> json) =>
      DiscordImportChannel(
        id: json['id'] as String,
        name: json['name'] as String,
        kind: json['kind'] as String,
        category: json['category'] as String?,
        messages: json['messages'] as int?,
        historyHidden: json['history_hidden'] as bool? ?? false,
      );
}
