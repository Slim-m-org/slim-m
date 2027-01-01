// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Why the server let this app into no encrypted call, in words its person can act on.
library;

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:slimm_api/api.dart' show CallRefusal, ConflictException;

/// Undecided by the owner on 2026-12-27: whether a 51st person reads that the call is full.
const _saysCallIsFull = true;

/// Null while undecided against, so that whoever asks falls back to more general words.
const String? callFullMessage = _saysCallIsFull
    ? 'This call is full. Encrypted calls hold 50 people.'
    : null;

/// The sentence for [error], or null when it is about something else.
///
/// [canEncrypt] is whether this app encrypts calls at all, so that only one that does is told to update.
String? callRefusalMessage(
  ConflictException error, {
  required bool canEncrypt,
  bool isBrowser = kIsWeb,
}) => switch (error.code) {
  CallRefusal.isEncrypted when isBrowser =>
    'This call is encrypted. Join it in the slim-m app.',
  CallRefusal.isEncrypted when canEncrypt =>
    'This call is encrypted. Update this app to join.',
  CallRefusal.isEncrypted =>
    'This call is encrypted. This app cannot join it yet.',
  CallRefusal.isFull => callFullMessage,
  _ => null,
};
