// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The signed-in session: the held token pair and its change streams.
library;

import 'dart:async';

import 'exceptions.dart';
import 'logging/app_log.dart';
import 'logging/failure.dart';
import 'models.dart';
import 'session_end.dart';

/// How long a rotation waits on the platform key store before carrying on without it.
///
/// Every 401 retry funnels through one rotation, so a wedged key store must cost one slow rotation, never every later request.
const storageDeadline = Duration(seconds: 5);

/// How long a refusal that did not end the session answers for the server.
///
/// Without it every request of the app sends its own refresh, which the server then rate limits.
const refusalStands = Duration(seconds: 15);

const _firstWriteAgain = Duration(seconds: 5);

/// Holds the current session and hands out the access token.
///
/// Kept separate from the client so storage (secure storage on device, memory
/// in tests) can vary without the client knowing, and so a refresh performed by
/// one call is visible to every other.
class SessionStore {
  SessionStore({
    TokenPair? tokens,
    Future<void> Function(TokenPair?)? onChange,
    this.sync,
    this.peers,
    DateTime Function() now = DateTime.now,
  })  : _tokens = tokens,
        _now = now,
        _onChange = onChange;

  /// How this session coordinates with other tabs sharing its storage; null where one process owns it.
  final SessionSync? sync;

  /// How this tab shares access tokens with the others on one cookie session; null everywhere else.
  final PeerTokens? peers;

  TokenPair? _tokens;
  final Future<void> Function(TokenPair?)? _onChange;

  /// Chains every [_onChange] call behind the last, so a slow write cannot
  /// finish after a faster later one and leave a stale value stored: without
  /// it, a rotation overtaking the sign-out that superseded it persists a
  /// token for a session that has ended.
  Future<void> _pending = Future<void>.value();

  final _changes = StreamController<TokenPair?>.broadcast();

  /// Emits whenever the session changes, including null when it ends.
  Stream<TokenPair?> get changes => _changes.stream;

  TokenPair? get tokens => _tokens;
  bool get isSignedIn => _tokens != null;

  int _signIns = 0;

  /// Counts the times somebody was signed in anew, so a late reply can tell it is about an earlier sign-in.
  int get signIns => _signIns;

  void _hold(TokenPair? tokens) {
    if (tokens != null && tokens.userId != _tokens?.userId) _signIns++;
    _tokens = tokens;
    _refusal = null;
  }

  final DateTime Function() _now;

  bool _clockRunsAhead = false;

  /// Whether the held access token is past its time, so a call carrying it would only be refused.
  ///
  /// Always false once a token fresh from the server looked (nearly) past its time too: this device's
  /// clock is ahead, and believing it would rotate before every call.
  bool get accessLapsed => !_clockRunsAhead && _isPast(_tokens);

  bool _isPast(TokenPair? tokens) =>
      tokens != null &&
      tokens.accessExpiresAt > 0 &&
      tokens.accessExpiresAt <= _now().millisecondsSinceEpoch;

  /// A server's token lasts 15 minutes, so a fresh one with less than this left says the clock is ahead.
  static const _freshAtLeast = Duration(minutes: 5);

  bool _looksShort(TokenPair? tokens) =>
      tokens != null &&
      tokens.accessExpiresAt > 0 &&
      tokens.accessExpiresAt <=
          _now().add(_freshAtLeast).millisecondsSinceEpoch;

  UnauthorizedException? _refusal;
  DateTime? _refusedAt;

  /// Records a refresh the server refused without saying that the sign-in is over.
  void noteRefusal(UnauthorizedException refusal) {
    _refusal = refusal;
    _refusedAt = _now();
    AppLog.warning(LogTag.auth,
        'A refresh was refused without ending the sign-in; keeping it',
        context: {'code': refusal.code ?? 'none'});
  }

  /// The refusal of a moment ago, which every call would otherwise ask the server for again.
  UnauthorizedException? get standingRefusal {
    final at = _refusedAt;
    if (_refusal == null || at == null) return null;
    final age = _now().difference(at);
    return age.isNegative || age >= refusalStands ? null : _refusal;
  }

  /// In-memory and announced immediately, same as always: nothing here
  /// depends on [_onChange], so a slow or hung persist layer never delays a
  /// live session from working. [settled] is the separate, explicit way to
  /// wait for durability.
  void set(TokenPair? tokens) {
    _hold(tokens);
    _changes.add(tokens);
    unawaited(_write(tokens));
  }

  /// Persists [tokens] ahead of [adopt] taking them up, waiting [storageDeadline] at most.
  ///
  /// Whether they are known to have landed; a write that failed is repeated until one does.
  Future<bool> store(TokenPair tokens) =>
      _write(tokens).timeout(storageDeadline, onTimeout: () => false);

  int _writes = 0;
  int _failedWrites = 0;
  Timer? _writeAgain;

  Future<bool> _write(TokenPair? tokens) {
    final onChange = _onChange;
    if (onChange == null) return Future.value(true);
    final write = ++_writes;
    _writeAgain?.cancel();
    // Caught, or an error here would poison every later write (see FileKeyStore).
    final landed = _pending.then((_) => onChange(tokens)).then((_) {
      _failedWrites = 0;
      return true;
    }, onError: (Object error, StackTrace stack) {
      reportFailure(LogTag.auth, 'save the sign-in', error, stack);
      if (write == _writes) _writeLater();
      return false;
    });
    _pending = landed;
    return landed;
  }

  /// A full disk or a locked key store passes; until then storage holds a token the server has replaced.
  void _writeLater() {
    if (_changes.isClosed) return;
    final wait = _firstWriteAgain * (1 << _failedWrites.clamp(0, 6));
    _failedWrites++;
    _writeAgain = Timer(wait, () => unawaited(_write(_tokens)));
  }

  /// The [lastEndReason] of a sign-out the person asked for themselves.
  static const signedOutByUser = 'signed out';

  SessionEnd? _lastEnd;

  /// Set while the person signs out: whatever the server answers meanwhile, they ended it.
  SessionEnd? endingAs;

  /// Why the session last ended, or null when it never has or somebody signed in since.
  SessionEnd? get lastEnd => isSignedIn ? null : _lastEnd;

  /// Ends the session. [reason] is recorded on [lastEndReason] and announced
  /// on [endings] so the app can say *why* somebody was signed out - the one
  /// thing a person who has just been thrown back to the sign-in screen
  /// cannot otherwise find out.
  void clear({
    String reason = signedOutByUser,
    SessionEnd end = SessionEnd.byUser,
  }) {
    _lastEnd = endingAs ?? end;
    _lastEndReason = reason;
    _endings.add(reason);
    set(null);
  }

  String? _lastEndReason;
  final _endings = StreamController<String>.broadcast();

  DateTime? _lastRotationAt;
  bool _lastRotationPersisted = false;

  /// Records that a refresh rotation completed, and whether its new pair
  /// reached storage before [settled]'s deadline, for [describeRejection].
  void noteRotation({required bool persisted}) {
    _clockRunsAhead = _looksShort(_tokens);
    _lastRotationAt = DateTime.now();
    _lastRotationPersisted = persisted;
  }

  /// Why a refresh was just rejected, in the terms that separate the
  /// candidate causes rather than the terms the server used.
  ///
  /// A rejection on a pair this process never rotated means what was loaded
  /// from storage at launch was already dead: a write that never landed, or
  /// another instance that spent it. A rejection seconds after a rotation
  /// means this process raced itself or lost the response. Those want
  /// different fixes and are indistinguishable from the sign-in screen, which
  /// is the only thing anybody sees today.
  String describeRejection() {
    final at = _lastRotationAt;
    if (at == null) {
      return 'credentials rejected; the stored pair was already spent at launch';
    }
    final age = DateTime.now().difference(at).inSeconds;
    final durable = _lastRotationPersisted ? 'persisted' : 'NOT persisted';
    return 'credentials rejected ${age}s after a rotation that was $durable';
  }

  /// Why the session last ended, or null if it never has in this process.
  String? get lastEndReason => _lastEndReason;

  /// Emits the reason each time the session ends. Separate from [changes],
  /// which reports every token rotation too.
  Stream<String> get endings => _endings.stream;

  /// Resolves once every [_onChange] triggered by [set] so far has settled,
  /// whether it succeeded or failed.
  ///
  /// It never completes before the write does, so anything awaiting it
  /// inherits the key store's worst case and must bound its own wait. A
  /// failed write resolves normally; only a hung one is a problem.
  Future<void> get settled => _pending;

  Future<void> dispose() {
    _writeAgain?.cancel();
    return Future.wait([_changes.close(), _endings.close()]);
  }

  /// The [lastEndReason] of a sign-out taken up from another tab.
  static const signedOutInAnotherTab = 'signed out in another tab';

  /// Takes up the pair another tab stored, or its sign-out.
  ///
  /// Memory only: whoever minted it already wrote it, and writing it back
  /// would race another tab's next rotation.
  void adopt(TokenPair? tokens, {String reason = signedOutInAnotherTab}) {
    _hold(tokens);
    if (tokens == null) {
      _lastEnd = SessionEnd.otherTab;
      _lastEndReason = reason;
      _endings.add(reason);
    }
    _changes.add(tokens);
  }

  /// Re-reads shared storage after another tab wrote to it.
  Future<void> reloadFromStorage() async {
    await adoptStoredRotation(adoptSignOut: true);
  }

  /// Takes up a newer access token another tab minted, so this tab never rotates just to replace one a peer already replaced.
  ///
  /// Without a newer one cached it asks its peers first, briefly, since the held token is the one that failed.
  Future<TokenPair?> adoptPeerToken() async {
    final source = peers;
    final held = _tokens;
    if (source == null || held == null) return null;
    var candidate = source.newest;
    if (!_outlives(candidate, held)) candidate = await source.ask();
    if (!identical(_tokens, held) || candidate == null) return null;
    if (!_outlives(candidate, held)) return null;
    adopt(candidate);
    return candidate;
  }

  /// Whether [other] is a live access token for the held account that outlasts the held one.
  bool _outlives(TokenPair? other, TokenPair held) =>
      other != null &&
      other.userId == held.userId &&
      other.accessToken.isNotEmpty &&
      other.accessToken != held.accessToken &&
      (held.accessToken.isEmpty ||
          other.accessExpiresAt > held.accessExpiresAt) &&
      other.accessExpiresAt >
          DateTime.now().millisecondsSinceEpoch + _peerTokenMargin;

  /// Takes up a token a peer just announced, if it replaces the one held.
  void takeUpPeerToken(TokenPair announced) {
    final held = _tokens;
    if (held != null && _outlives(announced, held)) adopt(announced);
  }

  /// Adopts the stored pair when it is not the one held, returning it.
  ///
  /// Null means this tab still holds the newest pair and must rotate itself.
  Future<TokenPair?> adoptStoredRotation({bool adoptSignOut = false}) async {
    final source = sync;
    final held = _tokens;
    if (source == null || held == null) return null;
    // A write still pending past the deadline, or failed, means storage holds an older pair than this one.
    var written = true;
    await settled.timeout(storageDeadline, onTimeout: () => written = false);
    if (!written || _failedWrites > 0) return null;
    final TokenPair? stored;
    try {
      stored = await source.readStored().timeout(storageDeadline);
    } on Object catch (error, stack) {
      AppLog.swallowed(
          LogTag.net, 'Could not read the shared session', error, stack);
      return null;
    }
    if (!identical(_tokens, held)) return null;
    if (stored == null) {
      if (adoptSignOut) adopt(null);
      return null;
    }
    // A web tab's stored hint has no token to take up: its cookie is already shared by every tab.
    final sameAccount = stored.userId == held.userId;
    if (sameAccount && stored.refreshToken.isEmpty) {
      // Another tab already spent this pair's legacy token into the cookie; sending it again reads as reuse.
      if (held.carriesRefreshToken) adopt(held.withoutRefreshToken());
      return null;
    }
    if (sameAccount && stored.refreshToken == held.refreshToken) return null;
    adopt(stored);
    return stored;
  }
}

const _peerTokenMargin = 10000;

/// Access tokens shared between the tabs of one cookie session.
///
/// A rotation kills the session's earlier access tokens, so the tab that rotates tells the others the new one.
/// The access token is already readable by page script, so sharing it adds no exposure.
abstract interface class PeerTokens {
  /// The newest pair another tab announced, if any.
  TokenPair? get newest;

  /// Tells the other tabs about a pair this tab just minted.
  void announce(TokenPair tokens);

  /// Asks the other tabs for a live pair, null when none answers in time.
  Future<TokenPair?> ask();
}

/// What a [SessionStore] needs when other tabs share its stored token pair.
///
/// Each tab holds its own in-memory pair, so a rotation in one leaves the
/// others on a refresh token the server has already spent.
abstract interface class SessionSync {
  /// Runs [body] while no other tab runs one, so only one tab rotates at a time.
  Future<T> exclusive<T>(Future<T> Function() body);

  /// The pair currently in shared storage, or null once a tab has signed out.
  Future<TokenPair?> readStored();
}
