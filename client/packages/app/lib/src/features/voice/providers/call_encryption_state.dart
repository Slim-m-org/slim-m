// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What the screens may say about a call's encryption (docs/call-encryption.md, section 7.3).
library;

import 'package:flutter/foundation.dart';
import 'package:slimm_api/api.dart' show NormalCallReason;

enum CallEncryptionPhase {
  /// No call, or a normal one; [CallEncryptionState.normalBecause] says why.
  off,

  /// This app encrypts, but nothing of the others can be opened yet.
  waitingForKeys,

  /// This app encrypts everything it sends and opens nothing that is not encrypted.
  encrypted,

  /// The call is not encrypted and has to be agreed to first; see `CallEncryptionController.agreeTo`.
  askFirst,

  /// This app could not encrypt, so it did not join or left; [CallEncryptionState.reason] says why.
  notPossible,
}

@immutable
class CallEncryptionState {
  const CallEncryptionState({
    this.phase = CallEncryptionPhase.off,
    this.channelId,
    this.reason,
    this.normalBecause,
    this.waiting = const {},
    this.cannotDecrypt = const {},
    this.leaving = const {},
    this.listsDiffer = const {},
    this.keptOut = const {},
    this.isDeaf = false,
  });

  final CallEncryptionPhase phase;
  final String? channelId;
  final String? reason;

  /// The server's word on why a call is a normal one.
  final NormalCallReason? normalBecause;

  /// Members whose key is on its way: "Connecting" on their tile.
  final Set<String> waiting;

  /// Members whose key has been missing for five seconds, or was refused: "Can't decrypt".
  final Set<String> cannotDecrypt;

  /// Members who left but can hear until the next key is in use.
  final Set<String> leaving;

  /// Members who go on seeing other people in this call than this app does.
  final Set<String> listsDiffer;

  /// Members turned away because their app cannot encrypt.
  final Set<String> keptOut;

  /// Nobody's key came on the second try either: time for a "Join again" button.
  final bool isDeaf;

  @override
  bool operator ==(Object other) =>
      other is CallEncryptionState &&
      other.phase == phase &&
      other.channelId == channelId &&
      other.reason == reason &&
      other.normalBecause == normalBecause &&
      other.isDeaf == isDeaf &&
      setEquals(other.waiting, waiting) &&
      setEquals(other.cannotDecrypt, cannotDecrypt) &&
      setEquals(other.leaving, leaving) &&
      setEquals(other.listsDiffer, listsDiffer) &&
      setEquals(other.keptOut, keptOut);

  @override
  int get hashCode => Object.hash(
    phase,
    channelId,
    reason,
    normalBecause,
    isDeaf,
    Object.hashAllUnordered(waiting),
    Object.hashAllUnordered(cannotDecrypt),
    Object.hashAllUnordered(leaving),
    Object.hashAllUnordered(listsDiffer),
    Object.hashAllUnordered(keptOut),
  );
}
