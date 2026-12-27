// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
library;

import 'dart:typed_data';

import 'package:slimm_api/api.dart';

import 'call_card.dart';

/// The server's part, which cannot open what it passes on.
abstract interface class CallKeyServer {
  Future<CallKeysState> putCard(Uint8List card);
  Future<CallKeysState> readKeys(String cardId);
  Future<void> sendKeys(String cardId, int number, List<SealedCallKey> keys);
  Future<void> wantKeys(String cardId, List<String> fromCards);
}

/// Where keys go to work: WebRTC's own key provider, never LiveKit's.
abstract interface class CallFrameKeys {
  /// Puts this app's key into [slot] and moves every running track to it.
  void useOwnKey(int slot, Uint8List key);

  /// Puts [noise] over a slot that is not in use.
  void clearOwnSlot(int slot, Uint8List noise);
  void setKey(String userId, int slot, Uint8List key);
  void clearSlot(String userId, int slot, Uint8List noise);
}

/// The call an app is in, and as whom.
class CallPlace {
  const CallPlace({
    required this.callId,
    required this.channelId,
    required this.userId,
    required this.serverKey,
    this.app = CallCard.installedApp,
    this.mayBeHere,
    this.isSecondTry = false,
  });

  final String callId;
  final String channelId;
  final String userId;

  /// The server's identity key as this app has pinned it (decision 0112).
  final Uint8List serverKey;
  final int app;

  /// For direct and group calls: whether a member belongs to the conversation, as the app
  /// itself knows it.
  final bool Function(String userId)? mayBeHere;

  /// Whether this app joined again because nobody's key came; it does that once.
  final bool isSecondTry;
}

/// Why a [CallKeySession] is over by itself.
enum CallKeyEnd {
  /// The account joined on another device. Never join again without being asked.
  replaced,

  /// That call is over; join again for the next one.
  callOver,
  full,

  /// The server takes no card from this app.
  refused,

  /// Nobody's key came. Join again by itself, once.
  nobodyHeard,
}

/// Somebody in the call, for showing.
class CallMember {
  const CallMember({
    required this.userId,
    required this.cardId,
    required this.isHeard,
    required this.isStuck,
  });

  final String userId;
  final String cardId;

  /// Whether this app has their newest key.
  final bool isHeard;

  /// Whether their key has been missing for five seconds.
  final bool isStuck;
}
