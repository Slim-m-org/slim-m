// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The deployment's custom emoji as the render side needs them: a name-to-id
/// index for resolving `:shortcode:`, and one emoji's image bytes.
///
/// Named `emoji_catalog_provider` rather than `emoji_catalog` because
/// `widgets/emoji_catalog.dart` already holds the unicode picker's catalog,
/// which is a different thing entirely: that one ships with the app, this one
/// is whatever the deployment uploaded.
library;

import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart';

import '../../../backoff.dart';
import '../../../providers/media_disk_caches.dart';
import 'emoji_image_cache.dart';
import 'kept_emoji_list.dart';
import '../../../providers/cache_for.dart';
import '../../../providers/providers.dart';
import '../../../semaphore.dart';
import 'emoji_fetch_failure.dart';
import 'emoji_keys.dart';
import 'emoji_list.dart';

/// Emoji name (already lower-case, the server normalises it) to emoji id, for
/// resolving a `:shortcode:` while rendering a message.
///
/// Reads [customEmojiProvider] rather than fetching `GET /emoji` again, so the
/// administration screen and every message row share one list and one
/// invalidation: uploading or deleting an emoji there invalidates that
/// provider, and the next frame renders through this index. Two providers over
/// the same endpoint would leave a freshly uploaded emoji unrenderable until
/// relaunch.
///
/// This provider is not `autoDispose`, which also keeps the (`autoDispose`)
/// list alive for the session: message rows come and go as a list scrolls, and
/// letting the last one out of the tree drop the set would refetch it as soon
/// as the next one arrived.
///
/// Empty while the set is loading and empty if the fetch failed, which is the
/// same answer in both cases on purpose: an unresolved shortcode renders as
/// the literal text the member typed, so a slow or broken emoji list degrades
/// to plain text rather than to a gap.
final customEmojiIndexProvider = Provider<Map<String, String>>((ref) {
  final emoji = ref.watch(customEmojiProvider).valueOrNull ?? const [];
  return {for (final e in emoji) e.name: e.id};
});

/// What each bot calls the emoji it brought along, by the emoji's id. In the
/// text such an emoji has a name the server made up, which tells nobody
/// anything.
final botEmojiNamesProvider = Provider<Map<String, String>>((ref) {
  final emoji = ref.watch(customEmojiProvider).valueOrNull ?? const [];
  return {
    for (final e in emoji)
      if (e.bot case final bot?) e.id: bot.name,
  };
});

/// What a bot's emoji without a picture is called: gone only once the server's
/// own set is here and does not have it, since a kept one may be older.
final unknownBotEmojiProvider = Provider<String>((ref) {
  final isKnown = ref.watch(
    customEmojiProvider.select(
      (s) => s.hasValue && !isKeptEmojiList(s.requireValue),
    ),
  );
  return isKnown ? removedEmojiWords : 'emoji';
});

const removedEmojiWords = 'removed emoji';

/// What the unlisted emoji `:name:` is called. Copied messages have more emoji of other servers
/// than the list names, and any of those has its picture under its name.
final unlistedEmojiProvider = Provider.autoDispose.family<String, String>((
  ref,
  token,
) {
  final words = ref.watch(unknownBotEmojiProvider);
  if (words != removedEmojiWords) return words;
  final image = customEmojiImageProvider(emojiNameOf(token));
  final picture = ref.watch(image);
  // A server still fetches those of a new copy, and tells of a changed set when it has more.
  ref.listen(customEmojiProvider, (_, next) {
    if (next is AsyncData && picture.hasError) ref.invalidate(image);
  });
  if (picture.hasValue) return withPlainEmojiNames(token);
  return picture.hasError ? removedEmojiWords : 'emoji';
});

/// How many [customEmojiImageProvider] fetches may be in flight at once in one
/// Space, across every family member. Each Space has its own, so one that hangs
/// holds up no other.
///
/// `Class::Asset` (`ratelimit/class.rs`) buckets attachment, avatar and emoji
/// reads together with a burst of 150 and a refill of 25/second; its own doc
/// comment sizes that burst for "a full member page plus a transcript's own
/// avatars", which `member_pane.dart`'s plain (non-lazy) `ListView` can
/// realise in full the moment the pane opens - every member's avatar, at
/// once, is the honest worst case that burst already has to absorb. The
/// picker grid is lazy (`GridView.builder` in `emoji_picker_grid.dart`), but
/// a phone-width sheet still mounts on the order of fifty cells at first
/// paint, and scrolling mounts more - so an unbounded picker competes with
/// that same avatar burst for the same 150 tokens rather than the handful of
/// rows the settings-screen fix (#942) left as the largest sanctioned burst
/// from one screen (that fix bounds it below 50 rows; see
/// `emoji_admin_screen_scale_test.dart`).
///
/// Six keeps the picker's own share small next to that: even if every
/// visible cell needs a fetch, six in flight plus the class's 25/second
/// refill clears them in a couple of seconds without ever holding more than
/// 4% of the burst at once, leaving the other 96% for whatever avatars are
/// resolving alongside it. Past this cap a cell's fetch simply waits its
/// turn instead of firing and risking a 429 - the queue this bounds is
/// exactly what let the unbounded version blow the budget in the first
/// place. The retry loop below stays as the safety net under it, not the
/// primary defence.
@visibleForTesting
const emojiImageFetchConcurrencyCap = 6;

final _emojiImageFetchLimiterProvider = Provider<Semaphore>(
  (ref) => Semaphore(emojiImageFetchConcurrencyCap),
);

/// The disk cache behind [customEmojiImageProvider], as its own provider so
/// a test can hand it an in-memory fake rather than touch a real filesystem.
///
/// Defaults to [NoopEmojiImageCache], not [createEmojiImageCache]: the real
/// backend's own doc explains why a container has to opt into it explicitly
/// (`main.dart` does, for the running app) rather than have every consumer,
/// including a widget test that never asked for it, reach `path_provider` by
/// default.
final emojiImageCacheProvider = Provider<EmojiImageCache>(
  (ref) => NoopEmojiImageCache(),
);

/// How long a fetch that exhausted every retry waits before quietly trying
/// again on its own, for whichever cell is still watching it. Each further
/// failure of that emoji in a row doubles the wait, up to [_cooldownCap].
///
/// Without this, the provider below (deliberately not `autoDispose`) would
/// cache a spent-out [RateLimitedException] as this emoji's answer for the
/// rest of the session - the same forever-broken image #945 stopped for the
/// common case, just still reachable on the rare path where every retry
/// below also lands on a 429. Comfortably past the retry loop's own longest
/// wait (2s, before the fourth and final attempt), so this does not race the
/// same window the retries already lost; the concurrency cap above is what
/// makes reaching this path rare in the first place.
///
/// A `var`, not a `const`, so a test can shrink it rather than spend ten real
/// seconds proving the heal actually happens.
@visibleForTesting
var emojiImageTombstoneCooldown = const Duration(seconds: 10);

const _cooldownCap = Duration(minutes: 5);

/// Failed rounds in a row by emoji id, outliving the image entries they pace.
final _emojiImageFailuresProvider = Provider<Map<String, int>>((ref) => {});

/// The first wait before an image fetch is retried after a rate limit; it doubles each time.
/// A `var` so a test can shrink it.
@visibleForTesting
var emojiImageRetryDelay = const Duration(milliseconds: 250);

/// How long a cell must stay on screen before its picture is asked for, so a fast scroll asks
/// for nothing it has already passed. A `var` so a test can shrink it.
@visibleForTesting
var emojiImageSettleDelay = const Duration(milliseconds: 100);

/// One rate limit holds back every picture still to be fetched, not only the one refused.
class _Pause {
  Future<void>? _over;

  bool get isHeld => _over != null;

  Future<void> over() async {
    while (_over != null) {
      await _over;
    }
  }

  void hold(Duration wait) {
    _over ??= Future<void>.delayed(wait).then((_) => _over = null);
  }
}

final _emojiImagePauseProvider = Provider<_Pause>((ref) => _Pause());

/// A slot taken once no pause is on, so that waiting one out holds none.
Future<void> _takeSlot(Semaphore slots, _Pause pause) async {
  while (true) {
    await pause.over();
    await slots.acquire();
    if (!pause.isHeld) return;
    slots.release();
  }
}

/// The most recently used emoji images whose bytes stay in memory unwatched.
final _recentEmojiImagesProvider = Provider<FileKeepAliveCache>(
  (ref) => FileKeepAliveCache(desktopMb: 12, phoneMb: 6),
);

/// One emoji's image bytes, by emoji id.
///
/// A fetched image is held after its last cell goes away, but only the most
/// recent [_recentEmojiImagesProvider] of them: the same emoji recurs down a
/// transcript, so evicting it at once would refetch it on the way back, while
/// a catalog of any size, at up to 1 MiB an image, must not sit in memory for
/// the whole session. An evicted image comes back from
/// [emojiImageCacheProvider], not the network.
///
/// A fetch whose last watcher went away while it waited its turn is dropped, so
/// scrolling past thousands does not leave the cells on screen behind them.
///
/// [emojiImageCacheProvider] is checked first, so a repeat visit - including
/// one on a later app launch, where this provider itself starts cold - can
/// skip the network (and the rate limit it shares with avatars) entirely.
/// A hit there is the primary defence against the picker's own burst; the
/// concurrency cap below only bounds what a genuine cache miss can do, which
/// is largest exactly once, the first time a deployment's catalog is seen.
///
/// A network fetch waits for one of its Space's slots before it ever reaches
/// the network, so no more than [emojiImageFetchConcurrencyCap] of these are
/// ever outstanding at once no matter how many cells mount together - the
/// picker grid does that on first paint, and the emoji settings screen used
/// to before #942 made its own list lazy. A rate limit holds the whole queue
/// back ([_Pause]), since every cell behind the refused one would be refused too.
///
/// The retry-with-backoff loop is the fallback, not the primary defence: with
/// the concurrency capped, a burst should rarely reach the limiter at all,
/// but a request already in flight when another caller's burst lands can
/// still draw a [RateLimitedException]. Retried the same way
/// `CanvasSync._fetchPage` retries a rate-limited page fetch, honouring the
/// response's own `Retry-After` when it carries one rather than only this
/// loop's fixed schedule. If every retry still fails, [_healAfterCooldown]
/// schedules one more attempt after [emojiImageTombstoneCooldown] rather than
/// leaving this emoji's answer permanently broken for a cell still on screen.
/// The same holds for a dropped connection or a 5xx, see [isPassingEmojiFailure].
final customEmojiImageProvider = FutureProvider.autoDispose
    .family<Uint8List, String>((ref, emojiId) {
      final recent = ref.read(_recentEmojiImagesProvider);
      return recent.file(
        ref,
        emojiId,
        name: serverScopedKey(ref.watch(serverUrlProvider), 'emoji-$emojiId'),
        load: () async {
          try {
            return await _loadEmojiImage(ref, emojiId);
          } on NotFoundException {
            // Held as the answer, or each row that scrolls by would ask again.
            rethrow;
          } catch (_) {
            recent.release(emojiId);
            rethrow;
          }
        },
      );
    });

/// A queued fetch nobody watches any more.
class _Unwanted implements Exception {
  const _Unwanted();
}

Future<Uint8List> _loadEmojiImage(Ref ref, String emojiId) async {
  // Only a lost watcher sets this: a plain read of the future never does.
  var unwatched = false;
  ref.onCancel(() => unwatched = true);
  ref.onResume(() => unwatched = false);
  final cache = ref.watch(emojiImageCacheProvider);
  // Scoped by server so one deployment's bytes can never answer another's emoji id.
  final cacheKey = serverScopedKey(ref.watch(serverUrlProvider), emojiId);
  final cached = await cache.read(cacheKey);
  if (cached != null) return cached;
  if (emojiImageSettleDelay > Duration.zero) {
    await Future<void>.delayed(emojiImageSettleDelay);
    if (unwatched) throw const _Unwanted();
  }

  final api = ref.watch(apiProvider);
  final pause = ref.read(_emojiImagePauseProvider);
  final slots = ref.read(_emojiImageFetchLimiterProvider);
  var delay = emojiImageRetryDelay;
  for (var attempt = 0; ; attempt++) {
    await _takeSlot(slots, pause);
    Uint8List? bytes;
    try {
      if (unwatched) throw const _Unwanted();
      bytes = (await api.fetchCustomEmojiImage(emojiId)).bytes;
    } on ApiException catch (e) {
      // Only a rate limit is retried in place; any other failure goes straight to the cooldown.
      if (e is! RateLimitedException || attempt >= 3) {
        if (isPassingEmojiFailure(e)) _healAfterCooldown(ref, emojiId);
        rethrow;
      }
      pause.hold(e.retryAfter ?? delay);
    } finally {
      slots.release();
    }
    if (bytes != null) {
      ref.read(_emojiImageFailuresProvider).remove(emojiId);
      await cache.write(cacheKey, bytes);
      return bytes;
    }
    delay *= 2;
  }
}

/// Schedules a self-invalidation of the currently-building
/// [customEmojiImageProvider] entry, so a rate limit that outlasted every
/// retry does not stay this emoji's answer forever. See
/// [emojiImageTombstoneCooldown]'s own doc for the wait.
void _healAfterCooldown(Ref ref, String emojiId) {
  final failures = ref.read(_emojiImageFailuresProvider);
  final earlier = failures[emojiId] ?? 0;
  failures[emojiId] = earlier + 1;
  final wait = Backoff(
    base: emojiImageTombstoneCooldown,
    cap: _cooldownCap,
  ).delay(earlier);
  askAgainWhileWatched(ref, wait);
}
