// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Tells the owner, wherever they are in the app, that a copy is done or
/// waits for them. Copying takes hours, so nobody stays on its page.
library;

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart';

import '../../../providers/admin_providers.dart';
import '../../../providers/providers.dart';
import '../../../sync/providers/sync_status.dart';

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
  final name = import.guildName ?? 'Your server';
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
    DiscordImportState.failed => (
      key: key,
      words: 'The copy of $name has ended. What is here stays.',
      isGood: false,
    ),
    _ => null,
  };
}

final _latestImportProvider = FutureProvider.autoDispose<DiscordImport?>((
  ref,
) async {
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

  try {
    final import = (await ref.watch(apiProvider).getDiscordImport()).import;
    if (import?.state == DiscordImportState.running) askAgain();
    return import;
  } on ApiException catch (error, stack) {
    // The page of the copy tells of failures; a server that cannot copy is one of them.
    AppLog.swallowed(LogTag.ui, 'ask how the copy goes', error, stack);
    return null;
  }
});

/// The keys of what was seen; null until they are read, so nothing flashes up.
final _seenProvider = FutureProvider<Set<String>>((ref) async {
  final prefs = await ref.watch(preferencesProvider.future);
  return {...?prefs.getStringList(_seenKey)};
});

final moveServerNewsProvider = Provider.autoDispose<MoveServerNews?>((ref) {
  final news = newsOf(
    ref.watch(_latestImportProvider).valueOrNull,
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
