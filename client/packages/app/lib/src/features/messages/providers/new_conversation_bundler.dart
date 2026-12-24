// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Keeps a wave of first messages from new people to a few alerts: the first
/// [newConversationsAlone] conversations in a [newConversationWindow] alert as
/// usual and the rest share one. Somebody already talked to is never held.
///
/// The chime and the desktop banner both ask here, so each message gets one answer.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_data/data.dart' hide Message;

import '../../../providers/providers.dart';

const newConversationsAlone = 3;
const newConversationWindow = Duration(minutes: 1);

final newConversationClockProvider = Provider<DateTime Function()>(
  (_) => DateTime.now,
);

/// What one direct message's alert should be.
sealed class ConversationAlert {
  const ConversationAlert();
}

/// Alerts as any message does.
final class OwnAlert extends ConversationAlert {
  const OwnAlert();
}

/// A conversation just joined the shared alert, which now counts [count].
final class SharedAlert extends ConversationAlert {
  const SharedAlert({required this.count, required this.window});

  final int count;

  /// When this wave began, which keeps one wave's alert apart from the next.
  final DateTime window;

  /// Only the alert's first appearance makes a sound.
  bool get opens => count == 1;
}

/// More from a conversation the shared alert already counts.
final class NoAlert extends ConversationAlert {
  const NoAlert();
}

final newConversationBundlerProvider = Provider<NewConversationBundler>(
  NewConversationBundler.new,
);

class NewConversationBundler {
  NewConversationBundler(this._ref);

  final Ref _ref;
  DateTime? _window;
  final _conversations = <String>[];
  final _answers = <String, Future<ConversationAlert>>{};

  /// For a direct [message] that has already earned an alert.
  Future<ConversationAlert> alertFor(api.Message message) {
    _expire();
    return _answers[message.id] ??= _decide(message);
  }

  void _expire() {
    final began = _window;
    if (began == null) return;
    if (_now().difference(began) < newConversationWindow) return;
    _window = null;
    _conversations.clear();
    _answers.clear();
  }

  DateTime _now() => _ref.read(newConversationClockProvider)();

  ConversationAlert? _known(String channelId) {
    final at = _conversations.indexOf(channelId);
    if (at < 0) return null;
    return at < newConversationsAlone ? const OwnAlert() : const NoAlert();
  }

  Future<ConversationAlert> _decide(api.Message message) async {
    if (message.mentionsMe) return const OwnAlert();
    final known = _known(message.channelId);
    if (known != null) return known;
    if (!await _isNew(message)) return const OwnAlert();
    // Another message of this conversation may have counted it meanwhile.
    final counted = _known(message.channelId);
    if (counted != null) return counted;
    final window = _window ??= _now();
    _conversations.add(message.channelId);
    final over = _conversations.length - newConversationsAlone;
    if (over <= 0) return const OwnAlert();
    return SharedAlert(count: over, window: window);
  }

  /// Never read, never written in, and nothing held from before this wave.
  Future<bool> _isNew(api.Message message) async {
    final store = await _ref.read(storeProvider.future);
    final row = await store.channelRow(message.channelId);
    if (row == null || row.kind != 'dm' || row.lastReadSeq > 0) return false;
    final selfId = _ref.read(sessionProvider).tokens?.userId;
    if (selfId != null &&
        await hasMessageFromIn(store, message.channelId, selfId)) {
      return false;
    }
    return !await store.hasMessageBefore(
      message.channelId,
      message.createdAt - newConversationWindow.inMilliseconds,
    );
  }
}
