// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The one list of a Space's custom emoji: kept on the device, and asked for again after a
/// failure that passes.
library;

import 'dart:async';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;

import '../../../backoff.dart';
import '../../../providers/emoji_news.dart';
import '../../../providers/providers.dart';
import '../../../sync/providers/sync_status.dart';
import 'emoji_fetch_failure.dart';
import 'kept_emoji_list.dart';

/// The wait before a failed list is asked for again, doubling up to [_retryCap].
@visibleForTesting
var emojiListRetryDelay = const Duration(seconds: 2);

const _retryCap = Duration(minutes: 2);

class _Failures {
  var inARow = 0;
}

final _failuresProvider = Provider<_Failures>((ref) => _Failures());

/// Every custom emoji in the deployment, oldest first.
///
/// The one list, not the administration screen's own: `customEmojiIndexProvider`
/// in `emoji_catalog_provider.dart` reads it too, so uploading or removing one
/// here is what makes the next message render (or stop rendering) it. Two
/// providers over `GET /emoji` would leave a freshly uploaded emoji
/// unrenderable until relaunch.
///
/// Its value is the kept list until the server answers; a failure keeps that value
/// beside the error.
final customEmojiProvider = FutureProvider.autoDispose<List<api.CustomEmoji>>((
  ref,
) async {
  ref.watch(syncResyncProvider);
  // Another manager or a bot can change the set at any time.
  ref.watch(emojiNewsProvider);
  final server = ref.watch(serverUrlProvider);
  final session = ref.watch(sessionProvider);
  final account = session.tokens?.userId;
  var isOutdated = false;
  var isAnswered = false;
  ref.onDispose(() => isOutdated = true);

  final read = ref.watch(apiProvider).listCustomEmoji();
  ref.read(emojiNewsProvider.notifier).reading(read);

  if (!ref.state.hasValue) {
    void showKept() {
      final prefs = ref.read(preferencesProvider).valueOrNull;
      if (prefs == null || isOutdated || isAnswered) return;
      final kept = keptEmojiList(prefs, server);
      if (kept != null) ref.state = AsyncData(kept);
    }

    if (ref.read(preferencesProvider).hasValue) {
      showKept();
    } else {
      unawaited(
        ref
            .read(preferencesProvider.future)
            .then((_) => showKept())
            .catchError(_logKeptFailure),
      );
    }
  }

  final failures = ref.read(_failuresProvider);
  try {
    final list = await read;
    isAnswered = true;
    failures.inARow = 0;
    if (!isOutdated) {
      final prefs = ref.read(preferencesProvider.future);
      unawaited(
        prefs
            .then((prefs) async {
              // A sign-out meanwhile has removed the list, which must stay removed.
              if (session.tokens?.userId != account) return;
              await keepEmojiList(prefs, server, list);
            })
            .catchError(_logKeptFailure),
      );
    }
    return list;
  } on api.ApiException catch (error) {
    isAnswered = true;
    if (!isOutdated && isPassingEmojiFailure(error)) {
      final named = error is api.RateLimitedException ? error.retryAfter : null;
      final wait = Backoff(
        base: emojiListRetryDelay,
        cap: _retryCap,
        jitterFraction: 0.5,
      ).delay(failures.inARow++);
      final retry = Timer(
        named != null && named > wait ? named : wait,
        ref.invalidateSelf,
      );
      ref.onDispose(retry.cancel);
    }
    rethrow;
  }
});

void _logKeptFailure(Object error, StackTrace stack) => api.AppLog.swallowed(
  api.LogTag.data,
  'Could not use the kept emoji list',
  error,
  stack,
);
