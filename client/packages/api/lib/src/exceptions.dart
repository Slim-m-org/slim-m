// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Typed failures, so callers branch on what happened rather than parsing
/// status codes at every call site.
library;

/// Base for anything the API layer can fail with.
sealed class ApiException implements Exception {
  const ApiException(this.message);

  final String message;

  @override
  String toString() => '$runtimeType: $message';
}

/// What became of a request that got no usable answer.
enum RequestFate {
  /// It surely never left this device, so nothing changed.
  neverSent,

  /// It may have reached the server and been carried out.
  maybeApplied,

  /// It only read, so there is nothing to have changed.
  readOnly,
}

/// The request never reached the server, or no usable reply came back.
/// Retryable, and [fate] says what can be known about a write, which is why
/// writes are keyed idempotently.
class TransportException extends ApiException {
  const TransportException(super.message,
      {this.fate = RequestFate.maybeApplied});

  final RequestFate fate;

  TransportException withFate(RequestFate fate) =>
      TransportException(message, fate: fate);
}

/// The connection failed under a request, as a socket the OS closed while the app slept does.
class ConnectionDroppedException extends TransportException {
  const ConnectionDroppedException(super.message, {super.fate});

  @override
  ConnectionDroppedException withFate(RequestFate fate) =>
      ConnectionDroppedException(message, fate: fate);
}

/// The reply arrived but is not JSON, so whatever answered is not a slim-m server.
class UnreadableReplyException extends TransportException {
  const UnreadableReplyException(super.message, {super.fate});

  @override
  UnreadableReplyException withFate(RequestFate fate) =>
      UnreadableReplyException(message, fate: fate);
}

/// The file being uploaded can no longer be read, so no retry can send it.
class UnreadableFileException extends ApiException {
  const UnreadableFileException(super.message);
}

/// Something other than the server has answered at its address for a while, so nothing was sent.
class ForeignAnswerException extends TransportException {
  const ForeignAnswerException(super.message)
      : super(fate: RequestFate.neverSent);

  /// Nothing was sent, whatever the request would have done.
  @override
  ForeignAnswerException withFate(RequestFate fate) => this;
}

/// The address answered, but not as a slim-m server: no valid `/version`.
/// Distinct from [TransportException], where nothing answered at all.
class NotASlimServerException extends ApiException {
  const NotASlimServerException(super.message);
}

/// Credentials are missing, expired, or revoked. The session should refresh
/// once; only a refusal that says the sign-in is over then signs the user out.
class UnauthorizedException extends ApiException {
  const UnauthorizedException(super.message, {this.code});

  /// The server's stable reason, such as `session_signed_out`, when it names one.
  final String? code;
}

/// The caller is authenticated but not allowed. Also returned for a channel
/// that does not exist, so absence is not distinguishable from denial.
class ForbiddenException extends ApiException {
  const ForbiddenException(
    super.message, {
    this.missingPermissions,
    this.code,
    this.timedOutUntil,
    this.timeoutReason,
    this.unexplained = false,
  });

  /// No slim-m error body came with it, so [message] is the app's own word for it.
  final bool unexplained;

  /// The server's own sentence for why, or null when it gave none worth showing.
  String? get reason =>
      unexplained || _bareRefusals.contains(message) ? null : message;

  /// Mirrors the two 403 sentences in the server's `http/error.rs` that name no reason.
  static const _bareRefusals = {
    'insufficient permissions',
    'cannot grant a permission you do not hold',
  };

  /// The permission bits the server says the caller lacked, when it names any
  /// (a channel overwrite write that would grant more than the caller holds).
  final int? missingPermissions;

  /// The server's stable reason, such as `role_hierarchy`, when it names one.
  final String? code;

  /// With [timedOutCode]: when the caller's timeout lifts, unix milliseconds.
  final int? timedOutUntil;

  /// With [timedOutCode], when the moderator gave one: the timeout's reason.
  final String? timeoutReason;

  /// The server's `code` values for a write refused in a channel the caller can
  /// see; mirror `http/write_refusal.rs`, `http/error.rs` and `http/pins.rs`.
  static const timedOutCode = 'timed_out';
  static const blockedCode = 'blocked';
  static const leftGroupCode = 'left_group';
  static const dmPinsCode = 'dm_pins_unavailable';

  /// A board read or write in a channel whose canvas is off; mirrors `http/error.rs`.
  static const canvasOffCode = 'canvas_off';

  /// An edit of a message the caller did not write; mirrors `http/messages.rs`.
  static const notAuthorCode = 'not_author';

  /// A moderator muted the caller in calls; mirrors `http/voice/voice_grants.rs`.
  static const voiceMutedCode = 'voice_muted';

  /// The Space switched raised hands off; mirrors `http/voice/voice_hands.rs`.
  static const raisedHandsOffCode = 'raised_hands_off';

  /// The server refused a moderation act on somebody of the caller's own rank.
  bool get isEqualRankRefusal => message == equalRankRefusal;

  /// The role ladder refused: the role or member is not below the caller's highest role.
  bool get isRoleLadderRefusal => code == roleLadderCode;

  /// Mirrors `LADDER_CODE` in the server's `http/role_ladder.rs`.
  static const roleLadderCode = 'role_hierarchy';

  /// The server wants the admin's own second factor before a policy change.
  bool get needsOwnSecondFactor => message == ownSecondFactorRefusal;

  /// Mirrors `EQUAL_RANK_REFUSED` in the server's `http/role_ladder.rs`.
  static const equalRankRefusal = 'you cannot act on someone of equal rank';

  /// Mirrors `POLICY_NEEDS_OWN_FACTOR` in the server's `http/space.rs`.
  static const ownSecondFactorRefusal =
      'turn on two-factor sign-in on your own account before changing the two-factor policy';
}

/// The target does not exist within a scope the caller can see.
class NotFoundException extends ApiException {
  const NotFoundException(super.message, {this.unexplained = false});

  /// No slim-m error body came with it, so it may be a proxy in front of a
  /// server that is restarting rather than the server saying it is gone.
  final bool unexplained;
}

/// The request collided with existing state, for example reusing a message id
/// that already belongs to a different channel or author.
class ConflictException extends ApiException {
  const ConflictException(
    super.message, {
    this.item,
    this.items = const [],
    this.code,
  });

  /// The server's stable reason, such as [onCallElsewhereCode], when it names one.
  final String? code;

  /// A press or a form for a bot that has no session with the server.
  static const botAwayCode = 'bot_away';

  /// An automatic rejoin refused: the account is on a call elsewhere by now.
  bool get isOnCallElsewhere => code == onCallElsewhereCode;

  /// Mirrors `ELSEWHERE_CODE` in the server's `http/voice/voice_one_call.rs`.
  static const onCallElsewhereCode = 'on_call_elsewhere';

  /// The [code] of a comeback refused because a moderator removed this account from the call.
  static const removedFromCallCode = 'removed_from_call';

  /// The [code] of a comeback refused because the call ended, as when a ring is declined.
  static const callEndedCode = 'call_ended';

  /// Deletes still wait, so ending the Discord link needs a choice about them.
  bool get needsHeldChoice => code == 'held_deletes';

  /// The entry of a batch request the server refused, when it names one.
  final ItemRefusal? item;

  /// Every entry the server refused, [item] first; empty when it names none.
  /// A server that sends no `items` list still names [item] here.
  final List<ItemRefusal> items;
}

/// A typed command the server would not run; mirrors `http/error.rs`.
const commandRefusedCode = 'command_refused';

/// Whether [error] says that a typed command cannot run, so its text belongs back in the composer.
bool isCommandRefusal(ApiException error) => switch (error) {
      BadRequestException(:final code) ||
      ConflictException(:final code) =>
        code == commandRefusedCode,
      _ => false,
    };

/// A reply that was to go to Discord as well, by somebody without an account there.
const discordAccountNeededCode = 'discord_account_needed';

/// A reply that was to go to Discord as well, but whose message is not there.
const notOnDiscordCode = 'not_on_discord';

/// Whether [error] only says that a reply cannot go to Discord; it could still be sent here.
bool isDiscordRefusal(ApiException error) =>
    error is BadRequestException &&
    (error.code == discordAccountNeededCode || error.code == notOnDiscordCode);

/// The request failed validation.
class BadRequestException extends ApiException {
  const BadRequestException(
    super.message, {
    this.item,
    this.items = const [],
    this.code,
  });

  /// The server's stable reason, such as [commandRefusedCode], when it names one.
  final String? code;

  /// The entry of a batch request the server refused, when it names one.
  final ItemRefusal? item;

  /// Every entry the server refused, [item] first; empty when it names none.
  /// A server that sends no `items` list still names [item] here.
  final List<ItemRefusal> items;
}

/// Which entry of a batch request the server refused and why, as the error
/// body's `item_index` and `item_code` say it, so no caller reads the sentence.
class ItemRefusal {
  const ItemRefusal(this.index, this.code, {this.error});

  /// Zero-based position in the request's list.
  final int index;

  /// A stable reason such as `name_taken`; an unknown one is still a refusal.
  final String code;

  /// The server's own sentence for this entry, when it sent one.
  final String? error;

  /// The error body's `items`, skipping any entry that is not well formed.
  static List<ItemRefusal> listFrom(Object? raw) => [
        if (raw is List)
          for (final entry in raw)
            if (entry is Map<String, dynamic> &&
                entry['index'] is int &&
                (entry['index'] as int) >= 0 &&
                entry['code'] is String)
              ItemRefusal(
                entry['index'] as int,
                entry['code'] as String,
                error:
                    entry['error'] is String ? entry['error'] as String : null,
              ),
      ];
}

/// Over the rate budget for this traffic class. Back off before retrying.
class RateLimitedException extends ApiException {
  const RateLimitedException(
    super.message, {
    this.retryAfter,
    this.waitedOut = false,
  });

  /// How long the response itself said to wait: a `Retry-After` header in
  /// seconds, else the body's `retry_after_seconds`. The body is read too
  /// because a browser hides the header from a cross-origin page unless the
  /// server exposes it. Null when neither is present or parseable, in which
  /// case a caller falls back to its own backoff.
  final Duration? retryAfter;

  /// Whether the client already waited and asked again as often as it does, so a caller need not start over.
  final bool waitedOut;
}

/// The server shed the request under load. Retry shortly.
class UnavailableException extends ApiException {
  const UnavailableException(super.message);
}

/// Something answered in the server's place: nothing secret was sent, and it is worth trying again.
class ServerNotAnsweringException extends UnavailableException {
  const ServerNotAnsweringException(super.message);
}

/// The deployment does not offer this feature at all, as opposed to offering it
/// and being briefly unable to serve it.
///
/// Distinct from [UnavailableException] because the right response is opposite:
/// hide the feature rather than retry it. A text-only self-host with no SFU is
/// a supported configuration, not a fault.
class NotConfiguredException extends ApiException {
  const NotConfiguredException(super.message);
}

/// An unexpected status, kept distinct so it is never silently treated as one
/// of the handled cases.
class ServerException extends ApiException {
  const ServerException(super.message, this.statusCode);

  final int statusCode;
}
