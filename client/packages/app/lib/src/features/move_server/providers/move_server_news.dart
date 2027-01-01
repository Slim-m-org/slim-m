// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Tells the owner, wherever they are in the app, that a copy is done or
/// waits for them. Copying takes hours, so nobody stays on its page.
library;

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart';

import '../../../providers/admin_providers.dart';
import '../../../providers/live_events.dart';
import '../../../providers/providers.dart';
import '../../../sync/providers/sync_settling.dart';
import 'host_move.dart';
import 'move_server.dart' show removalGoesOn;

const _seenKey = 'move_server_news_seen';

/// Older news is no news, such as on a new device long after the move.
const _staysNews = Duration(days: 7);

/// How often a copy that goes on is asked for away from its page; tests shrink it.
final moveServerNewsIntervalProvider = Provider<Duration>(
  (ref) => const Duration(seconds: 20),
);

/// One thing to tell, and [key] to remember that it was seen.
typedef MoveServerNews = ({String key, String words, bool isGood});

/// The key of the news that the copy with this id was stopped.
String stoppedKey(String importId) =>
    '$importId:${DiscordImportState.cancelled.name}:';

/// What [import] has to tell, or null. [host] knows why one with its bot ended.
MoveServerNews? newsOf(
  DiscordImport? import, {
  required DateTime now,
  DiscordHostMove? host,
}) {
  if (import == null) return null;
  final name = switch (import.guildName) {
    final name? when name.isNotEmpty => name,
    _ => 'Your server',
  };
  final key = '${import.id}:${import.state.name}:${import.problemCode ?? ''}';
  final ended = import.finishedAt;
  final isOld =
      ended != null &&
      now.millisecondsSinceEpoch - ended > _staysNews.inMilliseconds;
  return switch (import.state) {
    _ when isOld => null,
    DiscordImportState.done => (
      key: key,
      words: '$name is copied. Invite your people next.',
      isGood: true,
    ),
    DiscordImportState.paused when import.problem != null => (
      key: key,
      words: 'The copy of $name has paused. Nothing is lost.',
      isGood: false,
    ),
    DiscordImportState.failed
        when import.phase == 'agreement' &&
            import.origin == ImportOrigin.slack =>
      (key: key, words: 'The export could not be read.', isGood: false),
    DiscordImportState.failed when import.phase == 'agreement' => (
      key: key,
      words: 'The copy of $name ended before it began.',
      isGood: false,
    ),
    DiscordImportState.failed => (
      key: key,
      words:
          '${host?.ending ?? 'The copy of $name has ended.'} '
          'What is here stays.',
      isGood: false,
    ),
    // One with the owner's own bot is only ever stopped by them, here.
    DiscordImportState.cancelled when import.botOfHost => (
      key: stoppedKey(import.id),
      words:
          '${host?.ending ?? 'The copy of $name has stopped.'} '
          'What is here stays.',
      isGood: false,
    ),
    _ => null,
  };
}

/// Whether [overview] has something here to report on, copy again or remove.
bool hasImport(DiscordImportOverview overview) {
  if (overview.copied != null || removalGoesOn(overview)) return true;
  final import = overview.import;
  if (import == null) return false;
  return switch (import.state) {
    DiscordImportState.failed || DiscordImportState.cancelled => false,
    DiscordImportState.done =>
      (overview.removal?.finishedAt ?? -1) < import.createdAt,
    _ => true,
  };
}

typedef CopyStory = ({CopyStanding standing, String? words});

/// What a home says of the copy into its Space.
enum CopyStanding {
  none,

  /// The host's page waits for the owner to bring their server.
  toBring,
  goesOn,
  rests,

  /// It goes on once the owner has put something right at Discord.
  needsOwner,

  /// It ended before everything was here.
  stopped,
  isHere,
}

CopyStanding standingOf(DiscordImportOverview? overview) {
  if (overview == null) return CopyStanding.none;
  final DiscordImportOverview(:import, :hostMove) = overview;
  return switch (import?.state) {
    DiscordImportState.running || DiscordImportState.paused
        when import!.botOfHost && hostMove?.repair != null =>
      CopyStanding.needsOwner,
    DiscordImportState.running => CopyStanding.goesOn,
    DiscordImportState.paused => CopyStanding.rests,
    _ when overview.lastCopy?.state == DiscordImportState.done =>
      CopyStanding.isHere,
    DiscordImportState.cancelled ||
    DiscordImportState.failed when import!.botOfHost => CopyStanding.stopped,
    _ when hostMove?.isToBring ?? false => CopyStanding.toBring,
    _ => CopyStanding.none,
  };
}

/// What a home says to the owner while there is something to tell.
String? copyWordsOf(DiscordImportOverview? overview) {
  final host = overview?.hostMove;
  return switch (standingOf(overview)) {
    CopyStanding.none => null,
    CopyStanding.toBring when host?.state == DiscordHostMoveState.chosen =>
      '${host!.serverName} is chosen. Start the copy next.',
    CopyStanding.toBring =>
      'Bring your Discord server next, with its channels and old messages.',
    CopyStanding.goesOn =>
      'Your server is being copied. You can use the Space meanwhile.',
    CopyStanding.rests => 'The copy has paused. What is here stays.',
    CopyStanding.needsOwner => host!.repair!.words,
    // Why is said by the news above, and on the page of the copy.
    CopyStanding.stopped => 'The copy has stopped. What is here stays.',
    CopyStanding.isHere =>
      'Your channels and old messages are here. Invite your people next.',
  };
}

final copyStoryProvider = Provider.autoDispose<CopyStory>((ref) {
  final overview = ref.watch(latestImportOverviewProvider).valueOrNull;
  return (standing: standingOf(overview), words: copyWordsOf(overview));
});

/// The move on the host's page, for whoever owns the Space.
final hostMoveProvider = Provider.autoDispose<DiscordHostMove?>(
  (ref) => ref.watch(latestImportOverviewProvider).valueOrNull?.hostMove,
);

/// Where the copy stands, asked away from its page: for this news, the line
/// above the channels and [hasImportProvider]. The server tells an open app of
/// each step, and only the percent in between is asked for now and then.
final latestImportOverviewProvider =
    AsyncNotifierProvider.autoDispose<LatestImport, DiscordImportOverview?>(
      LatestImport.new,
    );

class LatestImport extends AutoDisposeAsyncNotifier<DiscordImportOverview?> {
  @override
  Future<DiscordImportOverview?> build() async {
    if (!ref.watch(roleLadderProvider.select((ladder) => ladder.isOwner))) {
      return null;
    }
    followLive(ref, (event) => event is DiscordImportChanged);
    Timer? timer;
    var disposed = false;
    ref.onDispose(() {
      disposed = true;
      timer?.cancel();
    });
    void askAgain() {
      if (disposed) return;
      final interval = ref.read(moveServerNewsIntervalProvider);
      timer = Timer(interval, ref.invalidateSelf);
    }

    final last = state.valueOrNull;
    final client = ref.watch(apiProvider);
    await syncSettled(ref);
    try {
      final overview = await client.getDiscordImport();
      final import = overview.import;
      if (import?.state == DiscordImportState.running) {
        askAgain();
        unawaited(_forgetMoveServerNews(ref.container, import!.id));
      } else if (botIsLeaving(overview)) {
        askAgain();
      }
      return overview;
    } on ApiException catch (error, stack) {
      // The page of the copy tells of failures; one that passes keeps the last answer.
      final isPassing =
          error is! NotFoundException && error is! ForbiddenException;
      if (isPassing) {
        askAgain();
      }
      AppLog.swallowed(LogTag.ui, 'ask how the copy goes', error, stack);
      return isPassing ? last : null;
    }
  }

  /// Takes what the page of the copy was just told, so both say the same.
  void see(DiscordImportOverview overview) => state = AsyncData(overview);
}

/// While a copy runs or is paused, when nothing offers to begin another one.
final copyRunsProvider = Provider.autoDispose<bool>(
  (ref) => ref.watch(
    latestImportOverviewProvider.select((asked) {
      final state = asked.valueOrNull?.import?.state;
      return state == DiscordImportState.running ||
          state == DiscordImportState.paused;
    }),
  ),
);

/// False until the server said otherwise, so a Space without a copy never shows a way to one.
final hasImportProvider = Provider.autoDispose<bool>(
  (ref) => ref.watch(
    latestImportOverviewProvider.select(
      (asked) => switch (asked.valueOrNull) {
        final overview? => hasImport(overview),
        null => false,
      },
    ),
  ),
);

/// The keys of what was seen; null until they are read, so nothing flashes up.
final _seenProvider = FutureProvider<Set<String>>((ref) async {
  final prefs = await ref.watch(preferencesProvider.future);
  return {...?prefs.getStringList(_seenKey)};
});

final moveServerNewsProvider = Provider.autoDispose<MoveServerNews?>((ref) {
  final overview = ref.watch(latestImportOverviewProvider).valueOrNull;
  final news = newsOf(
    overview?.import,
    now: DateTime.now(),
    host: overview?.hostMove,
  );
  final seen = ref.watch(_seenProvider).valueOrNull;
  return news == null || seen == null || seen.contains(news.key) ? null : news;
});

/// Remembers [key] as seen on this device.
Future<void> sawMoveServerNews(ProviderContainer container, String key) async {
  final prefs = await container.read(preferencesProvider.future);
  final seen = {...?prefs.getStringList(_seenKey), key};
  await prefs.setStringList(_seenKey, [...seen]);
  container.invalidate(_seenProvider);
}

/// A copy that goes on can stop again for the same reason, which is news again.
Future<void> _forgetMoveServerNews(
  ProviderContainer container,
  String importId,
) async {
  final prefs = await container.read(preferencesProvider.future);
  final seen = prefs.getStringList(_seenKey) ?? const [];
  final kept = seen.where((key) => !key.startsWith('$importId:')).toList();
  if (kept.length == seen.length) return;
  await prefs.setStringList(_seenKey, kept);
  container.invalidate(_seenProvider);
}
