// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The five words everybody in an encrypted call can compare (docs/call-encryption.md, section 5.4).
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart' show compute, kIsWeb;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_call_keys/call_keys.dart' show CallCrypto;

import '../../auth/providers/server_identity_words.dart' show bip39Words;
import 'call_encryption.dart';

/// Undecided by the owner on 2026-12-27: whether the details show the words.
const _showsCheckWords = true;

/// Not in a browser, where [compute] would hold up the page and the call in it.
final showsCheckWordsProvider = Provider<bool>(
  (_) => _showsCheckWords && !kIsWeb,
);

/// How long nobody may come or go before the words are made.
const checkWordsWait = Duration(seconds: 2);

Future<List<String>> _wordsOf(List<String> cards) async {
  final crypto = await CallCrypto.load();
  return crypto.callWords([
    for (final card in cards) base64.decode(card),
  ], bip39Words);
}

/// Makes the words of these cards, away from the interface: it takes 64 MiB and a moment.
final checkWordsMakerProvider =
    Provider<Future<List<String>> Function(Set<String> cards)>(
      (_) =>
          (cards) => compute(_wordsOf, cards.toList()),
    );

/// The cards of the running call once they stayed the same for [checkWordsWait]; null before.
final settledCallCardsProvider =
    NotifierProvider.autoDispose<_SettledCards, CallCards?>(_SettledCards.new);

class _SettledCards extends AutoDisposeNotifier<CallCards?> {
  Timer? _wait;

  @override
  CallCards? build() {
    final now = callEncryptionProvider.select((call) => CallCards(call.cards));
    ref
      ..onDispose(() => _wait?.cancel())
      ..listen(now, (_, next) {
        state = null;
        _settle(next);
      });
    _settle(ref.read(now));
    return null;
  }

  void _settle(CallCards cards) {
    _wait?.cancel();
    if (cards.all.isEmpty) return;
    _wait = Timer(checkWordsWait, () => state = cards);
  }
}

/// The words of the running call, made only while somebody looks; loading whenever they may be about to change.
final callCheckWordsProvider =
    NotifierProvider.autoDispose<_CheckWords, AsyncValue<List<String>>>(
      _CheckWords.new,
    );

class _CheckWords extends AutoDisposeNotifier<AsyncValue<List<String>>> {
  CallCards? _wanted;
  bool _isMaking = false;
  bool _isGone = false;

  @override
  AsyncValue<List<String>> build() {
    ref
      ..onDispose(() => _isGone = true)
      ..listen(settledCallCardsProvider, (_, next) {
        state = const AsyncLoading();
        _wanted = next;
        unawaited(_make());
      });
    _wanted = ref.read(settledCallCardsProvider);
    unawaited(_make());
    return const AsyncLoading();
  }

  /// One run at a time: each takes 64 MiB, so a list that changes meanwhile waits for the end of it.
  Future<void> _make() async {
    final cards = _wanted;
    if (_isMaking || cards == null) return;
    _isMaking = true;
    final alive = ref.keepAlive();
    final made = await AsyncValue.guard(
      () => ref.read(checkWordsMakerProvider)(cards.all),
    );
    if (_isGone) return;
    _isMaking = false;
    if (cards == _wanted) {
      state = made;
    } else {
      unawaited(_make());
    }
    alive.close();
  }
}

/// Cards that are equal when they are the same ones, so that nothing else in the state counts as a change.
class CallCards {
  const CallCards(this.all);

  final Set<String> all;

  @override
  bool operator ==(Object other) =>
      other is CallCards &&
      other.all.length == all.length &&
      other.all.containsAll(all);

  @override
  int get hashCode => Object.hashAllUnordered(all);
}
