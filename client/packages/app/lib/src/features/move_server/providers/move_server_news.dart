// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Tells the owner, wherever they are in the app, that a copy is done or
/// waits for them. Copying takes hours, so nobody stays on its page.
library;

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart';

import '../../../providers/admin_providers.dart';
import '../../../providers/providers.dart';
import '../../../sync/providers/sync_settling.dart';
import '../../../sync/providers/sync_status.dart';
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

/// What [import] has to tell, or null.
MoveServerNews? newsOf(DiscordImport? import, {required DateTime now}) {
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
      words: 'The copy of $name has ended. What is here stays.',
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

/// Where the copy stands, asked away from its page: for this news and for
/// [hasImportProvider]. Whatever starts or removes one asks again here.
final latestImportOverviewProvider =
    FutureProvider.autoDispose<DiscordImportOverview?>((ref) async {
      ref.watch(syncResyncProvider);
      if (!ref.watch(roleLadderProvider.select((ladder) => ladder.isOwner))) {
        return null;
      }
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

      final last = ref.state.valueOrNull;
      final client = ref.watch(apiProvider);
      await syncSettled(ref);
      try {
        final overview = await client.getDiscordImport();
        final import = overview.import;
        if (import?.state == DiscordImportState.running) {
          askAgain();
          final container = ref.container;
          unawaited(_forgetMoveServerNews(container, import!.id));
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
    });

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
  final news = newsOf(
    ref.watch(latestImportOverviewProvider).valueOrNull?.import,
    now: DateTime.now(),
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
