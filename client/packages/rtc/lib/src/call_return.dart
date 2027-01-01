// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Whether a call's engine may still dial, and who it asks before it reconnects.
library;

/// Answers with the token to reconnect with, or null to stay out; [held] is the token the call has.
///
/// Throwing means no answer could be had yet, and nothing is dialled until one is.
typedef AskBeforeRestart = Future<String?> Function(String held);

/// One room's say over its engine's own reconnects.
class CallReturn {
  CallReturn([this.ask]);

  /// Null asks nobody.
  final AskBeforeRestart? ask;

  /// The person hung up, or the call was let go of: nothing resumes or restarts.
  bool get over => _over;
  bool _over = false;

  void end() => _over = true;
}

/// What a session hands each room it builds.
class CallReturns {
  /// Set by the app before a join; the room built next keeps it.
  AskBeforeRestart? ask;

  CallReturn get current => _current;
  CallReturn _current = CallReturn();

  CallReturn next() => _current = CallReturn(ask);
}
