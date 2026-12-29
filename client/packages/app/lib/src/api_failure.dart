// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Turning a failed request into a sentence, in the one place both
/// `runGuarded` and a bespoke catch clause can share it.
///
/// `TransportException.message` carries a method, a path and a Dart
/// exception (`client_transport.dart`'s own doc says so), which is a log
/// line, not copy: nothing here may put one of those in front of a user.
library;

import 'package:slimm_api/api.dart' as api;

import 'format.dart';
import 'permissions.dart';

/// Whether a failed load is worth retrying on its own: a 403 is a lost permission, which a retry only meets again.
bool loadFailureRetries(Object error) => error is! api.ForbiddenException;

/// Whether [error] says that nobody answered for the server, as while it restarts: no connection, or a proxy's word for that.
bool isServerAway(Object error) => switch (error) {
  api.TransportException() || api.UnavailableException() => true,
  api.ServerException(:final statusCode) =>
    statusCode == 502 || statusCode == 504,
  _ => false,
};

/// Turns [e] into a plain sentence for [whatFailed] ("join the call"),
/// never the raw transport string a [api.TransportException] carries.
///
/// A [api.BadRequestException], [api.ConflictException] or explained
/// [api.ForbiddenException] appends the server's own reason, which is worth
/// reading; every other case names only what is safe to say without it.
String describeApiFailure(String whatFailed, api.ApiException e) => switch (e) {
  api.BadRequestException() =>
    'Could not $whatFailed. ${sentenceCase(e.message)}',
  api.ConflictException() =>
    'Could not $whatFailed. ${sentenceCase(e.message)}',
  api.ForbiddenException(missingPermissions: final int bits?) when bits != 0 =>
    'Could not $whatFailed: you cannot grant ${joinLabels(permissionLabels(bits))}.',
  // The Dock's registry served content the server refuses; its reason names the field.
  api.ServerException(statusCode: 502) =>
    'Could not $whatFailed. ${sentenceCase(e.message)}',
  // 413 and 507 are told apart on purpose: one is this file, the other is the whole server.
  api.ServerException(statusCode: 413) =>
    'Could not $whatFailed: it is too big.',
  api.ServerException(statusCode: 507) =>
    'Could not $whatFailed: this server has no storage left. Tell an admin.',
  // The body stopped arriving, which is the link's doing; a retry resumes it.
  api.ServerException(statusCode: 408) =>
    'Could not $whatFailed: the connection kept dropping. Try again.',
  api.ForbiddenException(isEqualRankRefusal: true) =>
    'Could not $whatFailed: you cannot act on someone of the same rank as you.',
  // The ladder's own reason names what was out of reach, a role or a member.
  api.ForbiddenException(isRoleLadderRefusal: true) =>
    'Could not $whatFailed: ${e.message}.',
  api.ForbiddenException(needsOwnSecondFactor: true) =>
    'Could not $whatFailed: turn on two-factor sign-in on your own account first.',
  api.ForbiddenException(
    code: api.ForbiddenException.timedOutCode,
    :final timedOutUntil,
    :final timeoutReason,
  ) =>
    'Could not $whatFailed: ${_timedOut(timedOutUntil, timeoutReason)}',
  api.ForbiddenException(code: api.ForbiddenException.blockedCode) =>
    'Could not $whatFailed: one of you has blocked the other.',
  api.ForbiddenException(code: api.ForbiddenException.leftGroupCode) =>
    'Could not $whatFailed: you are no longer in this group.',
  api.ForbiddenException(code: api.ForbiddenException.dmPinsCode) =>
    'Could not $whatFailed: pins are not available in direct messages.',
  api.ForbiddenException(code: api.ForbiddenException.notAuthorCode) =>
    'Could not $whatFailed: only its author can edit it.',
  api.ForbiddenException(code: api.ForbiddenException.voiceMutedCode) =>
    'Could not $whatFailed: a moderator muted you in calls.',
  // A module's word filter, a trial account, a missing second factor: the server says which.
  api.ForbiddenException(reason: final String reason) =>
    'Could not $whatFailed. ${sentenceCase(reason)}',
  api.ForbiddenException() =>
    'Could not $whatFailed: you are not allowed to do that.',
  api.UnauthorizedException() =>
    'Could not $whatFailed: you are signed out. Sign in and try again.',
  // A slow-mode refusal names its own wait; show it verbatim rather than the generic rate-limit wording below.
  api.RateLimitedException(retryAfter: final Duration _) =>
    'Could not $whatFailed: ${sentenceCase(e.message)}',
  api.RateLimitedException() =>
    'Could not $whatFailed: too many requests just now. '
        'Wait a moment and try again.',
  api.UnreadableFileException() =>
    'Could not $whatFailed: the file could not be read any more.',
  // Only a request that never left may promise that nothing changed.
  api.TransportException(fate: api.RequestFate.neverSent) =>
    'Could not $whatFailed: the server could not be reached. '
        'Nothing was changed.',
  api.TransportException(fate: api.RequestFate.readOnly) =>
    'Could not $whatFailed: the server could not be reached.',
  api.TransportException() =>
    'No answer from the server. It may still have worked, so check '
        'before you try to $whatFailed again.',
  api.ApiException() => 'Could not $whatFailed.',
};

/// How long a timeout has left, and its reason when the moderator gave one.
String _timedOut(int? until, String? reason) {
  final left = until == null
      ? null
      : DateTime.fromMillisecondsSinceEpoch(until).difference(DateTime.now());
  final when = left == null || left.isNegative
      ? 'you are timed out.'
      : 'you are timed out for another ${formatRemaining(left)}.';
  return reason == null || reason.trim().isEmpty
      ? when
      : '$when ${sentenceCase('reason: ${reason.trim()}')}';
}

/// The one error-handling entry for a caught failure: classifies [error],
/// logs it once under [tag], and returns the sentence to render.
///
/// Render it with `AppErrorState` or an inline caption, never a SnackBar. See
/// `docs/error-handling.md`.
String reportFailureSentence(
  String tag,
  String whatFailed,
  Object error, [
  StackTrace? stack,
  Map<String, Object?>? context,
]) {
  api.reportFailure(tag, whatFailed, error, stack, context);
  return error is api.ApiException
      ? describeApiFailure(whatFailed, error)
      : 'Could not $whatFailed.';
}

/// Normalizes a raw string this client did not write into the sentence
/// case and closing punctuation every hand-written message on the same
/// screen already carries: capitalizes the first letter and adds a
/// trailing period if it lacks terminal punctuation.
///
/// This never rewrites what the server said, only how the sentence is
/// cased and closed, so a validator's wording stays the validator's own -
/// the one place this display seam is allowed to touch a server string at
/// all.
String sentenceCase(String s) {
  if (s.isEmpty) return s;
  final capitalized = s[0].toUpperCase() + s.substring(1);
  return RegExp(r'[.!?]$').hasMatch(capitalized)
      ? capitalized
      : '$capitalized.';
}
