// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
library;

import 'dart:async';
import 'exceptions.dart';
import 'models.dart';
import 'client.dart';
import 'client_transport.dart';
import 'session_end.dart';

/// The `auth` tag: everything that starts, rotates, or ends a session.
///
/// Rotation lives here rather than with the transport that triggers it,
/// because what makes it delicate is the token, not the request. The refresh
/// token is single-use, so two rotations in flight at once spend it twice and
/// the server reads the second as a leak and revokes the session. One shared
/// future is what stops that.
extension SlimmApiAuth on SlimmApi {
  /// Creates an account and signs in. On an unclaimed deployment the first
  /// account also becomes its administrator.
  ///
  /// Once a deployment has been claimed, joining it takes an [inviteCode]: the
  /// server spends the code in the same transaction that creates the account,
  /// so there is no separate redeem step to get wrong, and a rejected signup
  /// leaves both the username and the code untouched.
  Future<TokenPair> register({
    required String username,
    String? displayName,
    required String password,
    required String deviceName,
    String? inviteCode,
    String? clientKind,
    String? clientVersion,
    String? installId,
    String? claimToken,
  }) async {
    final json = await send(
      'POST',
      '/auth/register',
      authenticated: false,
      body: {
        'username': username,
        if (displayName != null) 'display_name': displayName,
        'password': password,
        'device_name': deviceName,
        if (inviteCode != null) 'invite_code': inviteCode,
        if (claimToken != null) 'claim_token': claimToken,
        if (clientKind != null) 'client_kind': clientKind,
        if (clientVersion != null) 'client_version': clientVersion,
        if (installId != null) 'install_id': installId,
      },
    );
    final tokens = TokenPair.fromJson(json as Map<String, dynamic>);
    session.set(tokens);
    return tokens;
  }

  /// Creates a passwordless trial account through an invite that allows one,
  /// and signs in. Gate it on [Version.trialAccounts] and the invite's `allowTrial`.
  ///
  /// [signupKey] is a secret the caller made for this sign-up. Sent again with
  /// the same name and code within a few minutes, it gets back into the account
  /// whose answer was lost.
  Future<TokenPair> createTrialAccount({
    required String inviteCode,
    required String username,
    String? displayName,
    required String deviceName,
    String? clientKind,
    String? clientVersion,
    String? installId,
    String? signupKey,
  }) async {
    final json = await send(
      'POST',
      '/auth/trial',
      authenticated: false,
      body: {
        'invite_code': inviteCode,
        'username': username,
        if (displayName != null) 'display_name': displayName,
        'device_name': deviceName,
        if (clientKind != null) 'client_kind': clientKind,
        if (clientVersion != null) 'client_version': clientVersion,
        if (installId != null) 'install_id': installId,
        if (signupKey != null) 'signup_key': signupKey,
      },
    );
    final tokens = TokenPair.fromJson(json as Map<String, dynamic>);
    session.set(tokens);
    return tokens;
  }

  /// Sets a password on a trial account, making it a normal account.
  Future<void> keepTrialAccount(String password) => send(
        'POST',
        '/account/keep',
        body: {'password': password},
        expectNoContent: true,
      );

  /// Whether a live account already holds [username], compared in any letter
  /// case. Unauthenticated; gate it on [Version.usernameCheck].
  Future<bool> usernameExists(String username) async {
    final json = await send(
      'POST',
      '/auth/username/check',
      authenticated: false,
      body: {'username': username},
    );
    return (json as Map<String, dynamic>)['exists'] as bool;
  }

  /// Verifies a password, and either opens a session or reports that a second
  /// factor is still owed.
  ///
  /// The two outcomes are a sealed [SignInOutcome] rather than a nullable token
  /// pair, so a caller cannot forget the challenge case and sail on as if it
  /// were signed in. The server says which by answering 200 or 202; the
  /// password check and its timing-equalising decoy hash are identical either
  /// way, so whether an account has a factor is not learnable without the
  /// password.
  Future<SignInOutcome> login({
    required String username,
    required String password,
    required String deviceName,
    String? clientKind,
    String? clientVersion,
    String? installId,
  }) async {
    var status = 0;
    final json = await send(
      'POST',
      '/auth/login',
      authenticated: false,
      onStatus: (code) => status = code,
      body: {
        'username': username,
        'password': password,
        'device_name': deviceName,
        if (clientKind != null) 'client_kind': clientKind,
        if (clientVersion != null) 'client_version': clientVersion,
        if (installId != null) 'install_id': installId,
      },
    );
    final map = json as Map<String, dynamic>;
    if (status == 202) {
      return SignInChallenged(TotpChallenge.fromJson(map));
    }
    final tokens = TokenPair.fromJson(map);
    session.set(tokens);
    return SignedIn(tokens);
  }

  /// Rotates the session. Callers rarely need this directly; an unauthorized
  /// response triggers it automatically.
  ///
  /// Concurrent callers share one in-flight rotation: the refresh token is
  /// single-use, so two rotations would spend it twice and the server would
  /// treat the second as a leak and revoke the session.
  Future<TokenPair> refresh() {
    return link.refreshInFlight ??= _refreshOnce().whenComplete(() {
      link.refreshInFlight = null;
    });
  }

  Future<TokenPair> _refreshOnce() async {
    // The refresh token is the session: it must not reach a server nobody vouched for.
    await awaitTrust();
    Future<TokenPair> adoptOrRotate() async {
      final adopted =
          await session.adoptStoredRotation() ?? await session.adoptPeerToken();
      if (adopted != null) return adopted;
      final refusal = session.standingRefusal;
      if (refusal != null) throw refusal;
      return _rotate();
    }

    final sync = session.sync;
    return sync == null ? adoptOrRotate() : sync.exclusive(adoptOrRotate);
  }

  Future<TokenPair> _rotate() async {
    final current = session.tokens;
    if (current == null) {
      throw const UnauthorizedException('not signed in');
    }
    final TokenPair tokens;
    try {
      final json = await send(
        'POST',
        '/auth/refresh',
        authenticated: false,
        body: {
          // A web session's token is in the cookie; only a pre-cookie one is still sent, once.
          if (current.refreshToken.isNotEmpty)
            'refresh_token': current.refreshToken,
          if (clientReport case final report?) ...{
            'client_kind': report.kind,
            if (report.version case final version?) 'client_version': version,
          },
        },
      );
      tokens = TokenPair.fromJson(json as Map<String, dynamic>);
      // A cookie that answers for another account is never taken up as this one.
      if (tokens.userId != current.userId) {
        throw const UnauthorizedException(
            'the refreshed session is another account\'s');
      }
    } on UnauthorizedException catch (refusal) {
      // The session may have moved on, and then the refusal is not about it.
      if (identical(session.tokens, current)) {
        final end = sessionEndStatedBy(refusal, current);
        if (end == null) {
          // A tab that slept through another tab's Sign Out finds the cookie gone with the stored sign-in.
          if (refusal.code == 'session_cookie_missing') {
            await session.reloadFromStorage();
          }
          if (identical(session.tokens, current)) session.noteRefusal(refusal);
        } else {
          session.clear(reason: session.describeRejection(), end: end);
        }
      }
      rethrow;
    }
    // Signed out, or signed in as someone else, while this was in flight: never put the old account back.
    void requireSameSession() {
      if (!identical(session.tokens, current)) {
        throw const UnauthorizedException('signed out while refreshing');
      }
    }

    requireSameSession();
    // Stored before anything can use it: a used token retires the one a killed app would come back with.
    final persisted = await session.store(tokens);
    requireSameSession();
    session.adopt(tokens);
    session.peers?.announce(tokens);
    session.noteRotation(persisted: persisted);
    return tokens;
  }

  /// Mints a single-use ticket for opening a WebSocket.
  Future<Ticket> webSocketTicket() async {
    final json = await send('POST', '/auth/ws-ticket');
    return Ticket.fromJson(json as Map<String, dynamic>);
  }

  /// Ends this session. Any live WebSocket on it is closed by the server.
  ///
  /// [close] waits for it, and [abort] gives it up. [end] is why, for the sign-in screen.
  Future<void> logout({
    Future<void>? abort,
    SessionEnd end = SessionEnd.byUser,
  }) async {
    final signIn = session.signIns;
    final sent =
        send('POST', '/auth/logout', expectNoContent: true, abort: abort);
    link.logout = sent
        .then<void>((_) {}, onError: (Object _) {})
        .whenComplete(() => link.logout = null);
    await sent;
    _clearIfStill(signIn, end);
  }

  /// A reply this late may land after somebody signed in again, whom it says nothing about.
  void _clearIfStill(int signIn, [SessionEnd end = SessionEnd.byUser]) {
    if (session.signIns == signIn) session.clear(end: end);
  }

  /// Deletes the signed-in account. Irreversible.
  ///
  /// [password] is required, and [code] too while two-factor is on: a session
  /// token alone cannot destroy an account (decision 0048).
  ///
  /// A trial account has no password to give, so it leaves [password] null.
  Future<void> deleteAccount({String? password, String? code}) async {
    final signIn = session.signIns;
    await send(
      'DELETE',
      '/account',
      body: {
        if (password != null) 'password': password,
        if (code != null) 'code': code,
      },
      expectNoContent: true,
    );
    _clearIfStill(signIn);
  }
}
