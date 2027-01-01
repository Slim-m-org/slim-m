// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Making the stored files smaller: how far it is, asked again while it goes
/// on by itself.
library;

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart';

import '../../../format.dart';
import '../../../providers/admin_providers.dart' show spaceStorageProvider;
import '../../../providers/providers.dart';

/// How often one that goes on is asked for; tests shrink it.
final smallerFilesPollIntervalProvider = Provider<Duration>(
  (ref) => const Duration(seconds: 2),
);

/// Null from a server that cannot.
final smallerFilesProvider = FutureProvider.autoDispose<SmallerFiles?>((
  ref,
) async {
  Timer? timer;
  var disposed = false;
  ref.onDispose(() {
    disposed = true;
    timer?.cancel();
  });
  final SmallerFiles said;
  try {
    said = await ref.watch(apiProvider).getSmallerFiles();
  } on NotFoundException catch (error, stack) {
    AppLog.swallowed(
      LogTag.ui,
      'This server does not support media compression',
      error,
      stack,
    );
    return null;
  }
  final goesOn =
      said.state == SmallerFilesState.checking ||
      said.state == SmallerFilesState.running;
  if (goesOn && !disposed) {
    final interval = ref.read(smallerFilesPollIntervalProvider);
    timer = Timer(interval, ref.invalidateSelf);
  }
  return said;
});

/// What a person can do to it. Each write shows its answer by reading again.
final smallerFilesActionsProvider = Provider<SmallerFilesActions>(
  (ref) => SmallerFilesActions(ref.container),
);

class SmallerFilesActions {
  const SmallerFilesActions(this._container);

  final ProviderContainer _container;

  Future<void> check(SmallerFilesScope scope) =>
      _do((api) => api.checkSmallerFiles(scope));

  Future<void> start(int turn, SmallerFilesKinds kinds) => _do(
    (api) => api.startSmallerFiles(
      turn,
      pictures: kinds.hasPictures,
      videos: kinds.hasVideos,
    ),
  );

  Future<void> pause() => _do((api) => api.pauseSmallerFiles());

  Future<void> _do(Future<SmallerFiles> Function(SlimmApi api) ask) async {
    try {
      await ask(_container.read(apiProvider));
    } finally {
      // A refusal says that it stands elsewhere than this page thought.
      _container
        ..invalidate(smallerFilesProvider)
        ..invalidate(spaceStorageProvider);
    }
  }
}

/// Which files are made smaller, and what they are called together.
enum SmallerFilesKinds {
  both('file', 'images and videos'),
  pictures('image', 'images'),
  videos('video', 'videos');

  const SmallerFilesKinds(this._one, this.words);

  factory SmallerFilesKinds.of(SmallerFiles said) =>
      !said.videos ? pictures : (said.pictures ? both : videos);

  final String _one;

  /// As a sentence names them.
  final String words;

  bool get hasPictures => this != videos;
  bool get hasVideos => this != pictures;

  String count(int files) => countOf(files, _one, words);
}

extension SmallerFilesWorth on SmallerFilesFound {
  /// The kinds of files worth starting it for, null for neither.
  SmallerFilesKinds? get worthIt =>
      switch ((ofPictures.isWorthIt, ofVideos?.isWorthIt ?? false)) {
        (true, true) => SmallerFilesKinds.both,
        (true, false) => SmallerFilesKinds.pictures,
        (false, true) => SmallerFilesKinds.videos,
        (false, false) => null,
      };
}

/// `about 3 to 4 GB`, `about 800 MB to 1.2 GB`, one size when both read the
/// same, and `up to 4 GB` when it can be nothing at all.
String sizeRange(int from, int to) {
  final (low, high) = (formatByteSize(from), formatByteSize(to));
  if (low == high) return 'about $low';
  if (from <= 0) return 'up to $high';
  final unit = high.substring(high.lastIndexOf(' '));
  return low.endsWith(unit)
      ? 'about ${low.substring(0, low.length - unit.length)} to $high'
      : 'about $low to $high';
}

/// Why a pass that runs does nothing right now.
String smallerFilesWait(String reason) => switch (reason) {
  'copy' => 'Waiting for the server import to finish.',
  'export' => 'Waiting for the data export to finish.',
  'read_only' => 'Waiting: the Space is read-only.',
  'disk' => 'Waiting for free disk space.',
  'transcoder' => 'Waiting for the video transcoder.',
  _ => 'Waiting for another task to finish.',
};
