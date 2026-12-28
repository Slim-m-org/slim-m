// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The eight words everybody in an encrypted call can compare (docs/call-encryption.md, section 5.4).
library;

import 'dart:convert';

import 'package:flutter/foundation.dart' show compute;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_call_keys/call_keys.dart' show CallCrypto;

import '../../auth/providers/server_identity_words.dart' show bip39Words;
import 'call_encryption.dart';

/// Undecided by the owner on 2026-12-27: whether the details show the words.
const _showsCheckWords = true;

final showsCheckWordsProvider = Provider<bool>((_) => _showsCheckWords);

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

/// The words of the running call, made only while somebody looks; empty without a call.
final callCheckWordsProvider = FutureProvider.autoDispose<List<String>>((ref) {
  final cards = ref.watch(
    callEncryptionProvider.select((state) => _Cards(state.cards)),
  );
  if (cards.all.isEmpty) return const [];
  return ref.read(checkWordsMakerProvider)(cards.all);
});

/// Equal for the same cards, so that nothing else in the state makes the words again.
class _Cards {
  const _Cards(this.all);

  final Set<String> all;

  @override
  bool operator ==(Object other) =>
      other is _Cards &&
      other.all.length == all.length &&
      other.all.containsAll(all);

  @override
  int get hashCode => Object.hashAllUnordered(all);
}
