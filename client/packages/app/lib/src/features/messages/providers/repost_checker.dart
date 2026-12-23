// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Loads the extras of messages a list quotes but this run never loaded, while
/// that list is open, so a re-post of a blocked member can be told and hidden.
library;

import 'dart:async';
import 'dart:collection';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart'
    show AppLog, LogTag, RateLimitedException, SlimmApiMessages;

import '../../../providers/providers.dart';
import '../../channels/providers/threads.dart' show threadParentProvider;
import '../../members/providers/blocks_controller.dart';
import 'inbox.dart';
import 'message_extras.dart';

/// Requests in flight at once; the read budget is a rate, see [RepostChecker].
const repostCheckConcurrency = 3;

/// The wait after a refusal that names none.
const repostCheckPause = Duration(seconds: 1);

typedef QuotedMessage = ({String channelId, String messageId});

/// Watched by the inbox sheet and the unreads screen, never the home card, which shows no preview.
final inboxRepostCheckProvider = Provider.autoDispose<void>(
  (ref) => _checkQuoted(
    ref,
    inboxProvider,
    (entries) => [
      for (final e in entries)
        if (e.message case final m?) (channelId: m.channelId, messageId: m.id),
    ],
  ),
);

/// Watched by the Threads sheet for as long as it is open; each row asks about its own message as it is built.
///
/// A channel may have hundreds of threads and the server allows a few reads a second, for the whole app.
final threadsRepostCheckerProvider = Provider.autoDispose<RepostChecker>(
  RepostChecker.new,
);

/// Watched where an open thread shows the message it hangs off.
final threadParentRepostCheckProvider = Provider.autoDispose
    .family<void, String>(
      (ref, channelId) => _checkQuoted(
        ref,
        threadParentProvider(channelId),
        (parent) => [
          if ((parent.parentChannelId, parent.parentMessageId) case (
            final channelId?,
            final messageId?,
          ) when !parent.parentDeleted)
            (channelId: channelId, messageId: messageId),
        ],
      ),
    );

/// Checks what [shown] quotes, now and as it or the block list changes; nothing while nobody is blocked.
void _checkQuoted<T>(
  Ref ref,
  ProviderListenable<AsyncValue<T>> shown,
  List<QuotedMessage> Function(T value) quoted,
) {
  final checker = RepostChecker(ref);
  void check(AsyncValue<T> value) {
    if (ref.read(blocksProvider).ids.isEmpty) return;
    if (value.valueOrNull case final value?) checker.check(quoted(value));
  }

  ref.listen(shown, (_, next) => check(next), fireImmediately: true);
  // The block list can land after the list it applies to.
  ref.listen(
    blocksProvider.select((state) => state.ids.isEmpty),
    (_, _) => check(ref.read(shown)),
  );
}

/// A re-post's author is not kept locally, so a quoted message's extras are fetched and pinned.
///
/// Every message is asked for until it is answered: one the server refused for
/// its rate waits as long as the server said, and nothing else is asked meanwhile.
class RepostChecker {
  RepostChecker(this._ref)
    : _extras = _ref.read(messageExtrasProvider.notifier) {
    _ref.onDispose(() {
      _disposed = true;
      _pause?.cancel();
      _queue.clear();
      _extras.unpin(_pinned);
    });
  }

  final MessageExtrasController _extras;
  final Ref _ref;
  final _queue = Queue<QuotedMessage>();
  final _asked = <String>{};
  final _pinned = <String>[];
  Timer? _pause;
  var _running = 0;
  var _disposed = false;

  /// Newest [messages] first, so rows on screen never wait behind rows scrolled past.
  void check(List<QuotedMessage> messages) {
    final known = _ref.read(messageExtrasProvider);
    final unknown = <QuotedMessage>[];
    for (final m in messages) {
      if (!_asked.add(m.messageId)) continue;
      _extras.pin([m.messageId]);
      _pinned.add(m.messageId);
      if (known[m.messageId]?.fromMessage != true) unknown.add(m);
    }
    unknown.reversed.forEach(_queue.addFirst);
    _drain();
  }

  void _drain() {
    while (!_disposed &&
        !(_pause?.isActive ?? false) &&
        _running < repostCheckConcurrency &&
        _queue.isNotEmpty) {
      _running++;
      unawaited(_load(_queue.removeFirst()));
    }
  }

  void _waitOut(Duration? named) {
    if (_disposed) return;
    final wait = named == null || named <= Duration.zero
        ? repostCheckPause
        : named;
    _pause?.cancel();
    _pause = Timer(wait, _drain);
  }

  Future<void> _load(QuotedMessage m) async {
    try {
      final loaded = await _ref
          .read(apiProvider)
          .getMessage(channelId: m.channelId, messageId: m.messageId);
      if (!_disposed) _extras.applyMessages([loaded]);
    } on RateLimitedException catch (error, stack) {
      AppLog.swallowed(
        LogTag.ui,
        'The server is busy, so a re-post check waits',
        error,
        stack,
      );
      _queue.addFirst(m);
      _waitOut(error.retryAfter);
    } on Object catch (error, stack) {
      AppLog.swallowed(
        LogTag.ui,
        'Could not check a quoted message for a re-post',
        error,
        stack,
      );
    } finally {
      _running--;
      _drain();
    }
  }
}
