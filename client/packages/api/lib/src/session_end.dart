// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Which answers to a refresh end a sign-in, and what they say about it (decision 0162).
library;

import 'exceptions.dart';
import 'models.dart';

/// Why a session ended here.
enum SessionEnd {
  /// The person signed out in this app.
  byUser,

  /// Another tab of this browser ended it.
  otherTab,

  /// The person gave up a sign-in the server did not recognise.
  signInAgain,

  /// Ended on the server: a removed device, a changed password, a moderator.
  signedOut,

  /// Unused for longer than the server keeps a sign-in.
  expired,

  /// An already replaced refresh token came back, so the server ended it.
  reused,

  accountDeleted,

  /// Refused by a server too old to say why.
  refused,
}

/// The text every slim-m 401 carries; a server older than the codes sends it alone.
const _invalidCredentials = 'invalid credentials';

/// How recently a pair can have been renewed for "expired" to be a clock that is wrong.
///
/// Well below [_signInLasts].
const _renewedLately = Duration(days: 7);

/// How long the server and a browser's cookie keep a sign-in from its last renewal.
const _signInLasts = Duration(days: 30);

/// The end [refusal] of a refresh of [held] states, or null when it does not say the sign-in is over.
///
/// Null covers a login page or proxy answering 401, a database that does not know the token, a
/// request that arrived without its cookie, and any word this build does not know: the very same
/// sign-in may be accepted later. Not once its 30 days are over, when the server has swept the
/// token and the browser its cookie: then neither can say "expired" any more.
SessionEnd? sessionEndStatedBy(UnauthorizedException refusal, TokenPair held) =>
    switch (refusal.code) {
      'session_signed_out' => SessionEnd.signedOut,
      'session_expired' =>
        _renewedWithin(_renewedLately, held) ? null : SessionEnd.expired,
      'session_unknown' ||
      'session_cookie_missing' =>
        _renewedWithin(_signInLasts, held) ? null : SessionEnd.expired,
      'session_reused' => SessionEnd.reused,
      'account_deleted' => SessionEnd.accountDeleted,
      null when refusal.message == _invalidCredentials => SessionEnd.refused,
      _ => null,
    };

bool _renewedWithin(Duration time, TokenPair held) {
  final lapsed = DateTime.fromMillisecondsSinceEpoch(held.accessExpiresAt);
  return DateTime.now().difference(lapsed) < time;
}
