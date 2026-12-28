// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
library;

import 'dart:convert';
import 'dart:typed_data';

/// Why a call is a normal one (docs/call-encryption.md, sections 7 and 8).
enum NormalCallReason {
  /// The channel is set so.
  channel,

  /// The Space forbids encrypted calls.
  space,

  /// Whoever began it has an app that cannot encrypt.
  app,

  /// Whoever began it agreed to a call without.
  agreed,

  /// A reason newer than this client, or none given.
  unknown;

  static NormalCallReason parse(Object? wire) => switch (wire) {
        'channel' => channel,
        'space' => space,
        'app' => app,
        'agreed' => agreed,
        _ => unknown,
      };
}

/// What the server says a call is. Never a reason to draw a lock: only what
/// this app does itself is.
class CallMode {
  const CallMode.encrypted() : normalBecause = null;
  const CallMode.normal(NormalCallReason this.normalBecause);

  /// Null for an encrypted call.
  final NormalCallReason? normalBecause;

  bool get isEncrypted => normalBecause == null;

  /// Null when [json] says nothing of it, as every server without encrypted calls does.
  static CallMode? tryParse(Map<String, dynamic> json) =>
      switch (json['encrypted']) {
        true => const CallMode.encrypted(),
        false =>
          CallMode.normal(NormalCallReason.parse(json['normal_because'])),
        _ => null,
      };
}

/// The call a token is for.
class TokenCall {
  const TokenCall({required this.callId, required this.mode});

  final String callId;
  final CallMode mode;

  static TokenCall? tryParse(Object? json) {
    if (json is! Map<String, dynamic>) return null;
    final (id, mode) = (json['call_id'], CallMode.tryParse(json));
    if (id is! String || mode == null) return null;
    return TokenCall(callId: id, mode: mode);
  }
}

/// What a call is or would be, for showing before joining.
class CallEncryption {
  const CallEncryption({required this.mode, required this.isRunning});

  final CallMode mode;
  final bool isRunning;

  factory CallEncryption.fromJson(Map<String, dynamic> json) => CallEncryption(
        mode: CallMode.tryParse(json) ??
            const CallMode.normal(NormalCallReason.unknown),
        isRunning: json['running'] as bool? ?? false,
      );
}

/// Somebody's card in an encrypted call, as the server hands it on. Nothing in
/// it is checked yet: that is the work of the `call_keys` package.
class CallPerson {
  const CallPerson({
    required this.userId,
    required this.cardId,
    required this.card,
    required this.vouch,
    this.number = 0,
  });

  final String userId;
  final String cardId;
  final Uint8List card;
  final Uint8List vouch;

  /// The number of the newest key they sent, 0 for none.
  final int number;

  static CallPerson? tryParse(Map<String, dynamic> json) {
    final (user, id) = (json['user_id'], json['card_id']);
    final (card, vouch) = (_bytes(json['card']), _bytes(json['vouch']));
    final number = json['number'] ?? 0;
    if (user is! String || id is! String || number is! int) return null;
    if (card == null || vouch == null) return null;
    return CallPerson(
      userId: user,
      cardId: id,
      card: card,
      vouch: vouch,
      number: number,
    );
  }
}

/// A key sealed for one card.
class SealedCallKey {
  const SealedCallKey({required this.cardId, required this.sealed});

  /// Whose key it is when it was received, whom it is for when it is sent.
  final String cardId;
  final Uint8List sealed;
}

/// Everybody's cards in a call, and the kept keys for this app's card.
class CallKeysState {
  const CallKeysState({
    required this.callId,
    required this.people,
    required this.keys,
    required this.isComplete,
  });

  final String callId;
  final List<CallPerson> people;
  final List<SealedCallKey> keys;

  /// Whether somebody missing from [people] has left. False when in doubt.
  final bool isComplete;

  factory CallKeysState.fromJson(Map<String, dynamic> json) {
    final listed = _maps(json['people']);
    final people = listed.map(CallPerson.tryParse).nonNulls.toList();
    return CallKeysState(
      callId: json['call_id'] as String,
      people: people,
      keys: [
        for (final key in _maps(json['keys']))
          if ((key['from_card'], _bytes(key['sealed']))
              case (final String from, final Uint8List sealed))
            SealedCallKey(cardId: from, sealed: sealed),
      ],
      isComplete: json['complete'] == true && people.length == listed.length,
    );
  }
}

/// What a heartbeat brings back in an encrypted call.
class CallPulse {
  const CallPulse({
    required this.isKnown,
    required this.isReplaced,
    required this.isComplete,
    required this.numbers,
  });

  /// Whether the server has this app's card; if not, it is brought again.
  final bool isKnown;

  /// Whether the account joined on another device since.
  final bool isReplaced;
  final bool isComplete;

  /// The number of the newest key of each card.
  final Map<String, int> numbers;

  static CallPulse? tryParse(Object? json) {
    if (json is! Map<String, dynamic> || json['known'] is! bool) return null;
    return CallPulse(
      isKnown: json['known'] as bool,
      isReplaced: json['replaced'] == true,
      isComplete: json['complete'] == true,
      numbers: {
        for (final entry in _maps(json['numbers']))
          if ((entry['card_id'], entry['number'])
              case (final String card, final int number))
            card: number,
      },
    );
  }
}

/// Whether the Space allows encrypted calls, and how far its operator offers them.
class SpaceEncryptedCalls {
  const SpaceEncryptedCalls({required this.isAllowed, required this.available});

  final bool isAllowed;
  final EncryptedCallsAvailable available;

  factory SpaceEncryptedCalls.fromJson(Map<String, dynamic> json) =>
      SpaceEncryptedCalls(
        isAllowed: json['allowed'] as bool,
        available: EncryptedCallsAvailable.parse(json['available']),
      );
}

enum EncryptedCallsAvailable {
  off,

  /// Between two people and in groups.
  direct,

  /// In voice channels as well.
  all;

  /// A value newer than this client reads as off, so nothing is promised.
  static EncryptedCallsAvailable parse(Object? wire) => switch (wire) {
        'direct' => direct,
        'all' => all,
        _ => off,
      };
}

List<Map<String, dynamic>> _maps(Object? list) =>
    list is List ? list.whereType<Map<String, dynamic>>().toList() : const [];

Uint8List? _bytes(Object? wire) {
  if (wire is! String) return null;
  try {
    return base64.decode(wire);
  } on FormatException {
    return null;
  }
}
