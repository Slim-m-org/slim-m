// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
library;

import 'dart:convert';
import 'dart:typed_data';

import 'models.dart';

/// News of an encrypted call, sent only to the people in it.
sealed class CallKeyNews {
  const CallKeyNews();
}

/// Somebody's app has a card in the call. With [replaces], their earlier app is out.
class CallCardAdded extends CallKeyNews {
  const CallCardAdded({
    required this.person,
    this.replaces,
  });

  final CallPerson person;
  final String? replaces;
}

/// The server's word that somebody left, was removed or was given up.
class CallCardGone extends CallKeyNews {
  const CallCardGone({
    required this.userId,
    required this.cardId,
  });

  final String userId;
  final String cardId;
}

/// [userId] wanted in with an app that cannot encrypt, and was turned away.
class CallKeptOut extends CallKeyNews {
  const CallKeptOut({
    required this.userId,
  });

  final String userId;
}

/// The key of [fromCard] with [number], sealed for [toCard].
class CallKeySent extends CallKeyNews {
  const CallKeySent({
    required this.fromCard,
    required this.toCard,
    required this.number,
    required this.sealed,
  });

  final String fromCard;
  final String toCard;
  final int number;
  final Uint8List sealed;
}

/// The owner of [fromCard] lacks this account's newest key.
class CallKeyWanted extends CallKeyNews {
  const CallKeyWanted({
    required this.fromCard,
  });

  final String fromCard;
}

/// The frames above. One that cannot be read is dropped, and the numbers in the
/// next heartbeat show what is missing.
CallKeyNews? callKeyNews(Map<String, dynamic> frame) {
  switch (frame['type']) {
    case 'call.card':
      final person = CallPerson.tryParse(frame);
      if (person == null) return null;
      return CallCardAdded(
        person: person,
        replaces: frame['replaces'] as String?,
      );
    case 'call.card_gone':
      final (user, card) = (frame['user_id'], frame['card_id']);
      if (user is! String || card is! String) return null;
      return CallCardGone(
        userId: user,
        cardId: card,
      );
    case 'call.kept_out':
      final user = frame['user_id'];
      if (user is! String) return null;
      return CallKeptOut(userId: user);
    case 'call.keys':
      return _keySent(frame);
    case 'call.keys_wanted':
      final from = frame['from_card'];
      if (from is! String) return null;
      return CallKeyWanted(fromCard: from);
    default:
      return null;
  }
}

CallKeySent? _keySent(Map<String, dynamic> frame) {
  final (from, to) = (frame['from_card'], frame['to_card']);
  final (number, sealed) = (frame['number'], frame['sealed']);
  if (from is! String || to is! String) return null;
  if (number is! int || sealed is! String) return null;
  try {
    return CallKeySent(
      fromCard: from,
      toCard: to,
      number: number,
      sealed: base64.decode(sealed),
    );
  } on FormatException {
    return null;
  }
}
