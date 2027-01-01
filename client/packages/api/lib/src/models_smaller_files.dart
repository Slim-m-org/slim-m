// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Making the files that are stored in a Space smaller, `/space/storage/smaller`.
library;

/// Which files a check and the pass after it are about.
enum SmallerFilesScope {
  all,

  /// What a copied server brought and nobody here uploaded.
  copied,
}

enum SmallerFilesState { checking, checked, running, paused, done }

class FileAmount {
  const FileAmount({required this.files, required this.bytes});

  final int files;
  final int bytes;

  factory FileAmount.fromJson(Map<String, dynamic> json) =>
      FileAmount(files: json['files'] as int, bytes: json['bytes'] as int);
}

/// What making one kind of file smaller would bring, from trying some of them.
class SmallerFilesEstimate {
  const SmallerFilesEstimate({
    required this.tried,
    required this.savesFrom,
    required this.savesTo,
    required this.takesSeconds,
    required this.isWorthIt,
  });

  /// How many files it rests on.
  final int tried;

  /// Bytes they would lose, at least and at most.
  final int savesFrom;
  final int savesTo;
  final int takesSeconds;
  final bool isWorthIt;

  factory SmallerFilesEstimate.fromJson(Map<String, dynamic> json) =>
      SmallerFilesEstimate(
        tried: json['tried'] as int,
        savesFrom: json['saves_from'] as int,
        savesTo: json['saves_to'] as int,
        takesSeconds: json['takes_seconds'] as int,
        isWorthIt: json['is_worth_it'] as bool,
      );
}

/// What a check found; it changed nothing.
class SmallerFilesFound {
  const SmallerFilesFound({
    required this.pictures,
    required this.videos,
    required this.sounds,
    required this.others,
    required this.originals,
    required this.ofPictures,
    required this.ofVideos,
  });

  final FileAmount pictures;
  final FileAmount videos;
  final FileAmount sounds;
  final FileAmount others;

  /// Kept beside compressed uploads; all of them would go.
  final FileAmount originals;

  /// Worth it also for the kept originals alone.
  final SmallerFilesEstimate ofPictures;

  /// Null when no video transcoder was there to try them.
  final SmallerFilesEstimate? ofVideos;

  factory SmallerFilesFound.fromJson(Map<String, dynamic> json) {
    FileAmount amount(String key) =>
        FileAmount.fromJson(json[key] as Map<String, dynamic>);
    final ofVideos = json['video_estimate'] as Map<String, dynamic>?;
    return SmallerFilesFound(
      pictures: amount('pictures'),
      videos: amount('videos'),
      sounds: amount('sounds'),
      others: amount('others'),
      originals: amount('originals'),
      ofPictures: SmallerFilesEstimate.fromJson(json),
      ofVideos:
          ofVideos == null ? null : SmallerFilesEstimate.fromJson(ofVideos),
    );
  }
}

class SmallerFiles {
  const SmallerFiles({
    required this.state,
    required this.turn,
    required this.scope,
    required this.hasCopiedFiles,
    required this.hasVideoTranscoder,
    required this.pictures,
    required this.videos,
    required this.found,
    required this.total,
    required this.looked,
    required this.made,
    required this.savedBytes,
    required this.waitingFor,
  });

  /// Null before the first check, and after one that was stopped.
  final SmallerFilesState? state;

  /// Which check or pass this is, for the start to name.
  final int turn;
  final SmallerFilesScope scope;

  /// Whether [SmallerFilesScope.copied] is a choice.
  final bool hasCopiedFiles;

  /// Whether the operator set up the helper that videos need.
  final bool hasVideoTranscoder;

  /// The kinds of files a pass is about.
  final bool pictures;
  final bool videos;
  final SmallerFilesFound? found;

  /// Files to look at, or to try while it checks.
  final int total;
  final int looked;

  /// Files that got smaller or lost the original kept beside them.
  final int made;
  final int savedBytes;

  /// Why a running pass does nothing now: `copy`, `export`, `read_only`,
  /// `disk`, `helper`, or a word a later server adds.
  final String? waitingFor;

  factory SmallerFiles.fromJson(Map<String, dynamic> json) {
    final found = json['found'] as Map<String, dynamic>?;
    return SmallerFiles(
      state: SmallerFilesState.values.asNameMap()[json['state']],
      turn: json['turn'] as int,
      scope: SmallerFilesScope.values.asNameMap()[json['scope']] ??
          SmallerFilesScope.all,
      hasCopiedFiles: json['has_copied_files'] as bool,
      hasVideoTranscoder: json['has_video_transcoder'] as bool? ?? false,
      pictures: json['pictures'] as bool? ?? true,
      videos: json['videos'] as bool? ?? false,
      found: found == null ? null : SmallerFilesFound.fromJson(found),
      total: json['total'] as int,
      looked: json['looked'] as int,
      made: json['made'] as int,
      savedBytes: json['saved_bytes'] as int,
      waitingFor: json['waiting_for'] as String?,
    );
  }
}
