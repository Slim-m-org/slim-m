// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Jumping to a message from search or from the pins sheet: paging a
/// channel's history backwards until the target is loaded locally, or
/// giving up within a bound rather than paging forever.
///
/// Kept apart from `channel_history.dart`: that file owns one channel's
/// paging state, and this is the one-shot "find this specific message"
/// question layered over it, driven from wherever a message id is tapped
/// rather than from the transcript itself.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_data/data.dart' show MessageStore;

import '../../channels/providers/channel_history.dart';
import 'message_context_window.dart';
import 'message_page_size.dart';
import 'retention_policy.dart';
import '../../../providers/providers.dart';
import '../../../providers/session_scope.dart';

/// What a jump is doing right now.
sealed class MessageJumpState {
  const MessageJumpState();
}

class MessageJumpIdle extends MessageJumpState {
  const MessageJumpIdle();
}

/// Paging backwards, looking for [messageId] in [channelId].
class MessageJumpSeeking extends MessageJumpState {
  const MessageJumpSeeking(this.channelId, this.messageId, this.token);
  final String channelId;
  final String messageId;
  final int token;
}

/// The message is loaded locally. `MessageTranscript` consumes this exactly
/// once, by showing the row and flashing it, then calls
/// [MessageJumpController.consume] with [token] - never inferred from the
/// state going idle on its own, since a stale rebuild must not repeat either.
class MessageJumpArrived extends MessageJumpState {
  const MessageJumpArrived(this.channelId, this.messageId, this.token);
  final String channelId;
  final String messageId;
  final int token;
}

/// Paging never turned the message up within the bound. Whoever asked for the
/// jump says so plainly; a silent no-op is the one outcome worth avoiding
/// here.
class MessageJumpUnreachable extends MessageJumpState {
  const MessageJumpUnreachable(
    this.channelId,
    this.messageId,
    this.token, {
    this.blocked = false,
  });
  final String channelId;
  final String messageId;
  final int token;

  /// It was found, and is hidden because the reader blocked who wrote it.
  final bool blocked;
}

/// Paging stopped because a page of history could not be fetched, so nothing
/// is known about whether the message exists.
class MessageJumpFailed extends MessageJumpState {
  const MessageJumpFailed(this.channelId, this.messageId, this.token);
  final String channelId;
  final String messageId;
  final int token;
}

enum _Paged { more, stop, failed }

enum _Reach { arrived, tooFar, failed }

/// How many times a jump re-reads a message's depth that kept moving.
const _reachAttempts = 3;

/// Drives one jump at a time. A later [jumpTo] call always wins: its token
/// invalidates whatever loop an earlier call is still running, so two taps in
/// quick succession cannot have the first one's page finish and overwrite the
/// second's result.
class MessageJumpController extends StateNotifier<MessageJumpState> {
  MessageJumpController(this._ref) : super(const MessageJumpIdle());

  final Ref _ref;
  int _token = 0;

  /// Pages needed to fill a full transcript window, which is as far back as a
  /// jump can ever show anything: the store keeps no more than
  /// [channelWindowCeiling] rows per channel. Counted in messages, so the
  /// page-size setting changes how many requests that takes, not how far a
  /// jump reaches.
  int get _maxPages {
    final rows = _ref.read(messagePageSizeControllerProvider).rows;
    return (channelWindowCeiling / rows).ceil();
  }

  /// Looks for [messageId] in [channelId], paging older history in while it
  /// is not found. Safe to call again before a previous call has settled: the
  /// older call notices its token has moved on and stops touching [state].
  Future<void> jumpTo(String channelId, String messageId) async {
    final token = ++_token;
    state = MessageJumpSeeking(channelId, messageId, token);
    try {
      await _seek(channelId, messageId, token);
    } on Object catch (error, stack) {
      api.AppLog.swallowed(
        api.LogTag.ui,
        'Could not jump to a message',
        error,
        stack,
      );
      if (mounted && _token == token) {
        state = MessageJumpFailed(channelId, messageId, token);
      }
    }
  }

  Future<void> _seek(String channelId, String messageId, int token) async {
    final store = await _ref.read(storeProvider.future);
    final history = _ref.read(channelHistoryProvider(channelId).notifier);
    final maxPages = _maxPages;
    var fetchFailed = false;

    for (var page = 0; page <= maxPages; page++) {
      if (_token != token) return;
      final depth = await store.transcriptDepthOf(channelId, messageId);
      if (_token != token) return;
      if (depth != null) {
        final next = await _settle(history, store, (
          channelId,
          messageId,
          token,
        ), depth);
        if (next != null) state = next;
        return;
      }
      if (page == maxPages) break;
      final paged = await _pageOlder(history, store, channelId, token);
      if (paged == _Paged.failed) fetchFailed = true;
      if (paged != _Paged.more) break;
    }
    if (_token != token) return;
    final next = fetchFailed
        ? MessageJumpFailed(channelId, messageId, token)
        : await _openContext(channelId, messageId, token);
    if (_token == token) state = next;
  }

  /// The state a reached message ends in, or null once a newer jump replaced this one.
  Future<MessageJumpState?> _settle(
    ChannelHistoryController history,
    MessageStore store,
    (String, String, int) target,
    int depth,
  ) async {
    final (channelId, messageId, token) = target;
    final arrived = await _reach(
      history,
      store,
      channelId,
      messageId,
      depth,
      token,
    );
    if (_token != token) return null;
    final next = switch (arrived) {
      _Reach.arrived => _arriveLive(channelId, messageId, token),
      _Reach.tooFar => await _openContext(channelId, messageId, token),
      _Reach.failed => MessageJumpFailed(channelId, messageId, token),
    };
    return _token == token ? next : null;
  }

  /// A message the live window holds: any context window over it gives way.
  MessageJumpState _arriveLive(String channelId, String messageId, int token) {
    _ref.read(messageContextWindowProvider(channelId).notifier).close();
    return MessageJumpArrived(channelId, messageId, token);
  }

  /// For a message paging cannot reach: shows a read-only window around it
  /// instead. A message the server no longer has is the unreachable case, and
  /// a reader who went back to the present meanwhile has ended the jump.
  Future<MessageJumpState> _openContext(
    String channelId,
    String messageId,
    int token,
  ) async {
    try {
      final shown = await _ref
          .read(messageContextWindowProvider(channelId).notifier)
          .open(messageId);
      return shown
          ? MessageJumpArrived(channelId, messageId, token)
          : const MessageJumpIdle();
    } on api.NotFoundException {
      return MessageJumpUnreachable(channelId, messageId, token);
    } on Object catch (error, stack) {
      api.AppLog.swallowed(
        api.LogTag.sync,
        'Could not open the messages around a search hit',
        error,
        stack,
      );
      return MessageJumpFailed(channelId, messageId, token);
    }
  }

  /// Fetches the held rows down to the message before widening the window over
  /// them, or they would be drawn without the extras only a fetch carries.
  ///
  /// The depth is read again afterwards and the fetch repeated if it moved,
  /// since the fetch itself fills holes and live messages arrive meanwhile.
  Future<_Reach> _reach(
    ChannelHistoryController history,
    MessageStore store,
    String channelId,
    String messageId,
    int firstDepth,
    int token,
  ) async {
    var depth = firstDepth;
    for (var attempt = 0; attempt < _reachAttempts; attempt++) {
      if (depth > channelWindowCeiling) return _Reach.tooFar;
      final seq = await store.oldestSeqInWindow(channelId, depth);
      final stop =
          seq != null &&
          !await history.hydrateTo(seq, isCancelled: () => _token != token);
      if (stop) return _Reach.failed;
      final fresh = await store.transcriptDepthOf(channelId, messageId);
      if (fresh == null) return _Reach.tooFar;
      if (fresh == depth) {
        return history.widenWindowTo(depth) ? _Reach.arrived : _Reach.tooFar;
      }
      depth = fresh;
    }
    return _Reach.failed;
  }

  /// Pages one step older, and says whether the jump should keep looking.
  Future<_Paged> _pageOlder(
    ChannelHistoryController history,
    MessageStore store,
    String channelId,
    int token,
  ) async {
    // Seeded from the store, not trusted from the screen: a jump can run before any screen has built a frame for this channel.
    final oldest = await store.oldestLocalSeq(channelId);
    if (oldest == null) {
      // Nothing held to page back from, as in a thread never opened here: the newest page comes first.
      await history.hydrate();
      final isStillEmpty = await store.oldestLocalSeq(channelId) == null;
      return isStillEmpty || _token != token ? _Paged.stop : _Paged.more;
    }
    history.syncOldest(oldest);
    // A full window cannot take another page, so looking on would only spin.
    if (history.state.window >= channelWindowCeiling) return _Paged.stop;
    // Retried rather than left failed, or one stale failure wedges every jump at page zero forever.
    if (history.state.failed) {
      await history.retry();
    } else {
      await history.loadOlder();
    }
    if (_token != token) return _Paged.stop;
    if (history.state.failed) return _Paged.failed;
    return history.state.atStart ? _Paged.stop : _Paged.more;
  }

  /// Called once the arrived message has been shown and flashed, so nothing
  /// replays it later.
  void consume(int token) {
    if (!mounted) return;
    if (state case MessageJumpArrived(token: final t) when t == token) {
      state = const MessageJumpIdle();
    }
  }

  /// Called when an arrived message has no row to show, so the reader hears
  /// why instead of being left where they were. Unless a block hides it, it
  /// was found and may yet turn up, so that is a failure to try again.
  void lose(int token, {bool blocked = false}) {
    if (!mounted) return;
    if (state case MessageJumpArrived(
      :final channelId,
      :final messageId,
      token: final t,
    ) when t == token) {
      state = blocked
          ? MessageJumpUnreachable(channelId, messageId, token, blocked: true)
          : MessageJumpFailed(channelId, messageId, token);
    }
  }

  /// Called once the notice for an unreachable or failed jump has been shown.
  void dismissNotice(int token) {
    final shown = switch (state) {
      MessageJumpUnreachable(token: final t) => t,
      MessageJumpFailed(token: final t) => t,
      _ => null,
    };
    if (shown == token) state = const MessageJumpIdle();
  }

  /// Ends what a jump left in [channelId] once no screen shows it any more:
  /// the jump itself and the window it opened, which must not greet the next visit.
  void leave(String channelId) {
    if (!mounted) return;
    cancelFor(channelId);
    final window = messageContextWindowProvider(channelId);
    if (_ref.exists(window)) _ref.read(window.notifier).close();
  }

  /// Drops a jump still in flight or still waiting to be consumed for
  /// [channelId], called when the channel screen showing it is about to stop
  /// being that channel's - otherwise a jump neither finished nor consumed
  /// before the switch would replay against whatever channel is open next.
  void cancelFor(String channelId) {
    if (!mounted) return;
    final belongsHere = switch (state) {
      MessageJumpIdle() => false,
      MessageJumpSeeking(channelId: final c) => c == channelId,
      MessageJumpArrived(channelId: final c) => c == channelId,
      MessageJumpUnreachable(channelId: final c) => c == channelId,
      MessageJumpFailed(channelId: final c) => c == channelId,
    };
    if (!belongsHere) return;
    // Bumped so a seek still paging stops instead of writing Arrived for a channel nobody is on.
    _token++;
    state = const MessageJumpIdle();
  }
}

final messageJumpProvider =
    StateNotifierProvider<MessageJumpController, MessageJumpState>((ref) {
      followSession(ref);
      return MessageJumpController(ref);
    });

/// The highlight target for [channelId] right now: non-null only while a
/// jump has landed there and is still waiting for the transcript to consume
/// it. A plain function rather than a getter on the state itself, so a
/// caller never has to match the sealed type by hand.
({String messageId, int token})? jumpArrivalFor(
  MessageJumpState state,
  String channelId,
) {
  if (state case MessageJumpArrived(
    channelId: final c,
    :final messageId,
    :final token,
  ) when c == channelId) {
    return (messageId: messageId, token: token);
  }
  return null;
}

/// Whether a jump into [channelId] is still looking for its message.
bool jumpSeekingIn(MessageJumpState state, String channelId) =>
    state is MessageJumpSeeking && state.channelId == channelId;

/// The token of a jump into [channelId] that is looking or has just arrived.
int? jumpUnderWay(MessageJumpState state, String channelId) => switch (state) {
  MessageJumpSeeking(channelId: final c, :final token) ||
  MessageJumpArrived(
    channelId: final c,
    :final token,
  ) when c == channelId => token,
  _ => null,
};

/// A jump into [channelId] that ended without arriving: what to tell the
/// person, which jump it was, and whether asking again could change anything.
typedef JumpNotice = ({
  String text,
  String messageId,
  int token,
  bool retryable,
});

/// The notice for [state] when it is a refusal in [channelId], else null.
///
/// One place for the sentences, so `MessageJumpStatus`, the one reader, words
/// every outcome the same way.
JumpNotice? jumpNoticeFor(MessageJumpState state, String channelId) {
  return switch (state) {
    MessageJumpUnreachable(
      channelId: final c,
      :final messageId,
      :final token,
      :final blocked,
    )
        when c == channelId =>
      (
        text: blocked
            ? 'That message is hidden because you blocked who wrote it.'
            : 'Could not find that message. It may be deleted or too far back '
                  'to load.',
        messageId: messageId,
        token: token,
        retryable: false,
      ),
    MessageJumpFailed(channelId: final c, :final messageId, :final token)
        when c == channelId =>
      (
        text: 'Could not load older messages to find it. Try again.',
        messageId: messageId,
        token: token,
        retryable: true,
      ),
    _ => null,
  };
}
