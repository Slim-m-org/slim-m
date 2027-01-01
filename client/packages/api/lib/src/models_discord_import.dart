// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Copying a Discord server into the space.
library;

import 'models_discord_host_move.dart';
import 'models_slack_import.dart';

/// Where a copy is from. A server older than copies from Slack names none.
enum ImportOrigin {
  discord('Discord'),
  slack('Slack');

  const ImportOrigin(this.label);

  /// As people say it.
  final String label;

  static ImportOrigin parse(Object? name) =>
      name == slack.name ? slack : discord;
}

/// Where a copy is. An unknown state reads as [failed], which offers a new one.
enum DiscordImportState {
  /// For the owner of the Discord server to agree.
  waiting,

  /// They agreed; channels can be chosen.
  ready,
  running,
  paused,
  done,
  cancelled,
  failed;

  bool get isOver => this == done || this == cancelled || this == failed;
}

/// How missed messages are looked for at the end. In a later copy [counts]
/// compares everything that is here, and [quick] only the newest messages.
enum DiscordImportCheck { counts, quick, full, off }

class DiscordImportOverview {
  const DiscordImportOverview({
    required this.namesShown,
    this.import,
    this.lastCopy,
    this.heldBack = const {},
    this.removal,
    this.gone = const [],
    this.copied,
    this.hasVideoTranscoder = false,
    this.hostMove,
  });

  /// Whether people from Discord appear under their own names and pictures.
  final bool namesShown;

  /// The copy going on, or the last one; null when there never was one.
  final DiscordImport? import;

  /// The last copy with a report, or else with messages, that is still here;
  /// null while one goes on. A newer [import] can have been cancelled or failed.
  final DiscordImport? lastCopy;

  /// Per member the ids of roles they had on Discord that only an administrator gives.
  final Map<String, List<String>> heldBack;

  /// The removal of a copy that goes on, or the last one.
  final DiscordImportRemoval? removal;

  /// Channels Discord has nothing of any more, which an administrator decides about.
  final List<DiscordImportGone> gone;

  /// The server that a removal takes out, also when a newer import never got
  /// that far; null when nothing from Discord is here.
  final DiscordImportCopied? copied;

  /// Whether optimized files are videos too, after the copy.
  final bool hasVideoTranscoder;

  /// How the move stands on the page of whoever hosts this Space; null when
  /// nobody does, there is nothing to show, or the host does not say.
  final DiscordHostMove? hostMove;

  factory DiscordImportOverview.fromJson(Map<String, dynamic> json) {
    final import = json['import'] as Map<String, dynamic>?;
    final lastCopy = json['last_copy'] as Map<String, dynamic>?;
    final removal = json['removal'] as Map<String, dynamic>?;
    final copied = json['copied'] as Map<String, dynamic>?;
    final hostMove = json['host_move'] as Map<String, dynamic>?;
    return DiscordImportOverview(
      namesShown: json['names_shown'] as bool,
      import: import == null ? null : DiscordImport.fromJson(import),
      lastCopy: lastCopy == null ? null : DiscordImport.fromJson(lastCopy),
      heldBack: {
        for (final held in json['held_back'] as List<dynamic>? ?? const [])
          (held as Map<String, dynamic>)['user_id'] as String:
              (held['role_ids'] as List<dynamic>).cast<String>(),
      },
      removal: removal == null ? null : DiscordImportRemoval.fromJson(removal),
      gone: [
        for (final gone in json['gone'] as List<dynamic>? ?? const [])
          DiscordImportGone.fromJson(gone as Map<String, dynamic>),
      ],
      copied: copied == null ? null : DiscordImportCopied.fromJson(copied),
      hasVideoTranscoder: json['has_video_transcoder'] as bool? ?? false,
      hostMove: hostMove == null ? null : DiscordHostMove.fromJson(hostMove),
    );
  }
}

/// A Discord server of which something is here.
class DiscordImportCopied {
  const DiscordImportCopied({
    this.origin = ImportOrigin.discord,
    required this.guildId,
    required this.guildName,
    required this.hasPeople,
  });

  final ImportOrigin origin;
  final String guildId;

  /// What a removal wants typed.
  final String guildName;

  /// Whether people without an account here are left, whom hiding names is about.
  final bool hasPeople;

  factory DiscordImportCopied.fromJson(Map<String, dynamic> json) =>
      DiscordImportCopied(
        origin: ImportOrigin.parse(json['origin']),
        guildId: json['guild_id'] as String,
        guildName: json['guild_name'] as String,
        hasPeople: json['has_people'] as bool,
      );
}

/// A copied channel or thread that Discord has nothing of any more.
class DiscordImportGone {
  const DiscordImportGone({
    required this.channelId,
    required this.question,
    required this.name,
    required this.isDeleted,
    required this.messages,
    required this.isDeleting,
  });

  final String channelId;

  /// What an answer has to name, so that it is never taken for one to a later question.
  final int question;
  final String name;

  /// Deleted on Discord with its threads, and not only empty there.
  final bool isDeleted;

  /// How many of its messages were here when it was noticed.
  final int messages;

  /// It was decided that they go, and that is going on.
  final bool isDeleting;

  factory DiscordImportGone.fromJson(Map<String, dynamic> json) =>
      DiscordImportGone(
        channelId: json['channel_id'] as String,
        question: json['question'] as int,
        name: json['name'] as String,
        isDeleted: json['is_deleted'] as bool,
        messages: json['messages'] as int,
        isDeleting: json['is_deleting'] as bool,
      );
}

/// Taking a copied server out again. The counts grow while it goes on.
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

  /// Null while it goes on.
  final int? finishedAt;
  final int messages;
  final int channels;
  final int roles;
  final int emoji;
  final int people;

  /// Channels and threads that stay because members use them.
  final int channelsKept;
  final int rolesKept;

  /// The first names of what stays, with `#` or `@` before each.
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
        kept: (json['kept'] as List<dynamic>).cast<String>(),
      );
}

class DiscordImport {
  const DiscordImport({
    required this.id,
    this.origin = ImportOrigin.discord,
    this.export,
    required this.state,
    required this.phase,
    required this.botName,
    this.botOfHost = false,
    required this.space,
    this.spaceConfirmed = false,
    required this.options,
    required this.progress,
    this.privateThreadsFit,
    required this.createdAt,
    this.guildId,
    this.guildName,
    this.code,
    this.codeSecondsLeft,
    this.problem,
    this.problemCode,
    this.inviteUrl,
    this.report,
    this.finishedAt,
  });

  final String id;
  final ImportOrigin origin;

  /// The file of a copy from Slack, until that copy is over.
  final SlackExport? export;
  final DiscordImportState state;

  /// agreement, structure, people, history or finishing.
  final String phase;
  final String botName;

  /// Whether it is the bot of whoever hosts the server, whose token the owner
  /// never had. An older server does not say.
  final bool botOfHost;

  /// The address the owner sees as the one that receives everything.
  final String space;

  /// Whether that address was set on the server; otherwise the owner is warned.
  final bool spaceConfirmed;
  final DiscordImportOptions options;
  final DiscordImportProgress progress;

  /// How many private threads of the server fit here, those copied before included.
  final int? privateThreadsFit;
  final int createdAt;
  final String? guildId;
  final String? guildName;

  /// What the owner gives the bot's `/move start` as `code`, while [state] is waiting.
  final String? code;
  final int? codeSecondsLeft;

  /// Why it paused by itself or failed.
  final String? problem;

  /// What kind of [problem] it is, such as [tokenRefused]; null when nothing
  /// is wrong, and a later server may name kinds unknown here.
  final String? problemCode;

  /// Discord's page that adds the bot to a server, while its token is held.
  final String? inviteUrl;

  /// Discord takes the bot's token no longer; the copy waits for another one.
  static const tokenRefused = 'token_refused';
  final DiscordImportReport? report;
  final int? finishedAt;

  factory DiscordImport.fromJson(Map<String, dynamic> json) {
    final report = json['report'] as Map<String, dynamic>?;
    final export = json['export'] as Map<String, dynamic>?;
    return DiscordImport(
      origin: ImportOrigin.parse(json['origin']),
      export: export == null ? null : SlackExport.fromJson(export),
      id: json['id'] as String,
      state: DiscordImportState.values.firstWhere(
        (s) => s.name == json['state'],
        orElse: () => DiscordImportState.failed,
      ),
      phase: json['phase'] as String,
      botName: json['bot_name'] as String,
      botOfHost: json['bot_of_host'] as bool? ?? false,
      space: json['space'] as String,
      spaceConfirmed: json['space_confirmed'] as bool? ?? false,
      options: DiscordImportOptions.fromJson(
        json['options'] as Map<String, dynamic>,
      ),
      progress: DiscordImportProgress.fromJson(
        json['progress'] as Map<String, dynamic>,
      ),
      privateThreadsFit: json['private_threads_fit'] as int?,
      createdAt: json['created_at'] as int,
      guildId: json['guild_id'] as String?,
      guildName: json['guild_name'] as String?,
      code: json['code'] as String?,
      codeSecondsLeft: json['code_seconds_left'] as int?,
      problem: json['problem'] as String?,
      problemCode: json['problem_code'] as String?,
      inviteUrl: json['invite_url'] as String?,
      report: report == null ? null : DiscordImportReport.fromJson(report),
      finishedAt: json['finished_at'] as int?,
    );
  }
}

class DiscordImportOptions {
  const DiscordImportOptions({
    this.channels,
    this.identity = true,
    this.privateThreads = true,
    this.files = true,
    this.optimizeFiles,
    this.avatars = true,
    this.everyoneRights = false,
    this.check = DiscordImportCheck.counts,
  });

  /// Discord ids of the channels to copy; null for everything.
  final List<String>? channels;

  /// Take over the server's name and picture.
  final bool identity;
  final bool privateThreads;
  final bool files;

  /// Store pictures smaller and do not keep what was sent; null on a server
  /// that cannot.
  final bool? optimizeFiles;
  final bool avatars;

  /// Give everyone the rights they have on Discord in a space that is in use.
  final bool everyoneRights;
  final DiscordImportCheck check;

  factory DiscordImportOptions.fromJson(Map<String, dynamic> json) =>
      DiscordImportOptions(
        channels: (json['channels'] as List<dynamic>?)?.cast<String>(),
        identity: json['identity'] as bool? ?? true,
        privateThreads: json['private_threads'] as bool? ?? true,
        files: json['files'] as bool? ?? true,
        optimizeFiles: json['optimize_files'] as bool?,
        avatars: json['avatars'] as bool? ?? true,
        everyoneRights: json['everyone_rights'] as bool? ?? false,
        check: DiscordImportCheck.values.firstWhere(
          (c) => c.name == json['check'],
          orElse: () => DiscordImportCheck.counts,
        ),
      );

  Map<String, Object?> toJson() => {
        if (channels != null) 'channels': channels,
        'identity': identity,
        'private_threads': privateThreads,
        'files': files,
        if (optimizeFiles != null) 'optimize_files': optimizeFiles,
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
    this.messagesChecked = 0,
    this.messagesToCheck = 0,
    this.secondsLeft,
    this.waitingFor,
  });

  final int channels;
  final int channelsDone;
  final int messages;

  /// What Discord counts, which is not always exact.
  final int messagesExpected;
  final int filesWaiting;
  final int filesFailed;

  /// What a later copy compares with what is here already; both 0 in a first one.
  final int messagesChecked;
  final int messagesToCheck;

  /// An estimate, null until there is a speed.
  final int? secondsLeft;

  /// Why nothing moves: Discord is `away` or `busy`. Null while it answers.
  final String? waitingFor;

  factory DiscordImportProgress.fromJson(Map<String, dynamic> json) =>
      DiscordImportProgress(
        channels: json['channels'] as int,
        channelsDone: json['channels_done'] as int,
        messages: json['messages'] as int,
        messagesExpected: json['messages_expected'] as int,
        filesWaiting: json['files_waiting'] as int,
        filesFailed: json['files_failed'] as int,
        messagesChecked: json['messages_checked'] as int? ?? 0,
        messagesToCheck: json['messages_to_check'] as int? ?? 0,
        secondsLeft: json['seconds_left'] as int?,
        waitingFor: json['waiting_for'] as String?,
      );
}

class DiscordImportReport {
  const DiscordImportReport({
    required this.channels,
    required this.messages,
    required this.people,
    required this.seconds,
    required this.differences,
    this.smallerPictures = 0,
    this.smallerSavedBytes = 0,
  });

  final int channels;
  final int messages;
  final int people;
  final int seconds;

  /// Pictures stored smaller than they were sent, and what that saved.
  final int smallerPictures;
  final int smallerSavedBytes;

  /// Everything that is not as it was on Discord.
  final List<DiscordImportDifference> differences;

  factory DiscordImportReport.fromJson(Map<String, dynamic> json) =>
      DiscordImportReport(
        channels: json['channels'] as int,
        messages: json['messages'] as int,
        people: json['people'] as int,
        seconds: json['seconds'] as int,
        smallerPictures: json['smaller_pictures'] as int? ?? 0,
        smallerSavedBytes: json['smaller_saved_bytes'] as int? ?? 0,
        differences: [
          for (final d in json['differences'] as List<dynamic>)
            DiscordImportDifference.fromJson(d as Map<String, dynamic>),
        ],
      );
}

class DiscordImportDifference {
  const DiscordImportDifference({
    required this.kind,
    required this.subject,
    required this.detail,
    required this.count,
  });

  /// Such as `file_missing`; a later server may send kinds unknown here.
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

/// A channel of the Discord server to choose.
class DiscordImportChannel {
  const DiscordImportChannel({
    required this.id,
    required this.name,
    required this.kind,
    this.category,
    this.messages,
    this.privateThreads,
    this.historyHidden = false,
    this.isNew = false,
    this.isCounting = false,
  });

  /// Discord's id.
  final String id;
  final String name;

  /// text, voice or forum.
  final String kind;
  final String? category;
  final int? messages;

  /// Open and archived; null when Discord took too long, and where there cannot be any.
  final int? privateThreads;

  /// Somebody sees it on Discord but not its history, and will not see the copy.
  final bool historyHidden;

  /// Discord made it after the last copy of this server.
  final bool isNew;

  /// [messages] is not known yet, and asking again in a while says it.
  final bool isCounting;

  factory DiscordImportChannel.fromJson(Map<String, dynamic> json) =>
      DiscordImportChannel(
        id: json['id'] as String,
        name: json['name'] as String,
        kind: json['kind'] as String,
        category: json['category'] as String?,
        messages: json['messages'] as int?,
        privateThreads: json['private_threads'] as int?,
        historyHidden: json['history_hidden'] as bool? ?? false,
        isNew: json['is_new'] as bool? ?? false,
        isCounting: json['counting'] as bool? ?? false,
      );
}
