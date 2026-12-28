// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What a new account does before it is in; docs/join-checks.md has the states and the words.
library;

/// The `code` of the 403 an account gets from every route that is not for somebody who still waits.
const joinPendingCode = 'join_pending';

/// The `code` of the 403 for letting in somebody whose role the caller could not give by hand.
const joinRoleNeededCode = 'join_role_needed';

/// One step of a new account. [unknown] is one a newer server has: wait for it like [approval].
enum JoinStep {
  rules,
  link,
  email,
  approval,
  unknown;

  static JoinStep parse(Object? wire) => values.firstWhere(
        (step) => step.name == wire,
        orElse: () => unknown,
      );
}

/// Why somebody waits, for whoever lets people in. [unknown] reads as "waits to be let in".
enum JoinReason {
  approval('approval'),
  returning('returning'),
  link('link'),
  notFound('not_found'),
  email('email'),
  unknown('');

  const JoinReason(this.wire);

  final String wire;

  static JoinReason parse(Object? wire) => values.firstWhere(
        (reason) => reason.wire == wire,
        orElse: () => unknown,
      );
}

/// Whether new people have to be let in, as `/version` tells before anybody signs up.
enum ApprovalAhead {
  never,
  sometimes,
  always;

  static ApprovalAhead parse(Object? wire) => values.firstWhere(
        (ahead) => ahead.name == wire,
        orElse: () => sometimes,
      );
}

/// What a new account has to expect, from `/version`.
class JoinChecksAhead {
  const JoinChecksAhead({
    this.rules = false,
    this.link = false,
    this.email = false,
    this.approval = ApprovalAhead.never,
    this.linkProviders = const [],
  });

  final bool rules;
  final bool link;
  final bool email;
  final ApprovalAhead approval;

  /// `discord` and `slack`, whichever can be linked.
  final List<String> linkProviders;

  factory JoinChecksAhead.fromJson(Map<String, dynamic> json) =>
      JoinChecksAhead(
        rules: json['rules'] as bool? ?? false,
        link: json['link'] as bool? ?? false,
        email: json['email'] as bool? ?? false,
        approval: ApprovalAhead.parse(json['approval']),
        linkProviders: _strings(json['link_providers']),
      );
}

/// Where the caller's own account stands.
class JoinStatus {
  const JoinStatus({
    required this.waiting,
    required this.steps,
    this.since,
    this.expiresAt,
    this.link,
    this.email,
  });

  /// Whether any step is open. False for every member.
  final bool waiting;

  /// The open steps, in the order to show them.
  final List<JoinStep> steps;
  final int? since;

  /// When the account goes if nobody lets them in; null when only the rules are left, or no time runs.
  final int? expiresAt;
  final JoinLinkStep? link;
  final JoinEmailStep? email;

  /// Whether the app itself opens: a member, or somebody with only the rules left to accept.
  bool get canOpenSpace => steps.every((step) => step == JoinStep.rules);

  factory JoinStatus.fromJson(Map<String, dynamic> json) => JoinStatus(
        waiting: json['waiting'] as bool,
        steps: [
          for (final step in json['steps'] as List<dynamic>)
            JoinStep.parse(step),
        ],
        since: json['since'] as int?,
        expiresAt: json['expires_at'] as int?,
        link: switch (json['link']) {
          final Map<String, dynamic> link => JoinLinkStep.fromJson(link),
          _ => null,
        },
        email: switch (json['email']) {
          final Map<String, dynamic> email => JoinEmailStep.fromJson(email),
          _ => null,
        },
      );
}

class JoinLinkStep {
  const JoinLinkStep({required this.providers, required this.notFound});

  final List<String> providers;

  /// An account is linked and does not count: not in the copied place, or somebody came in with it.
  final bool notFound;

  factory JoinLinkStep.fromJson(Map<String, dynamic> json) => JoinLinkStep(
        providers: _strings(json['providers']),
        notFound: json['not_found'] as bool? ?? false,
      );
}

class JoinEmailStep {
  const JoinEmailStep({
    required this.available,
    required this.codeSent,
    this.codeExpiresAt,
  });

  /// Whether mails can be sent at all right now.
  final bool available;

  /// Whether a code was asked for that has not run out.
  final bool codeSent;
  final int? codeExpiresAt;

  factory JoinEmailStep.fromJson(Map<String, dynamic> json) => JoinEmailStep(
        available: json['available'] as bool? ?? false,
        codeSent: json['code_sent'] as bool? ?? false,
        codeExpiresAt: json['code_expires_at'] as int?,
      );
}

/// The answer to asking for a code, the same whether or not a mail went out.
class JoinEmailSent {
  const JoinEmailSent({
    required this.expiresAt,
    required this.resendAfterSeconds,
  });

  final int expiresAt;
  final int resendAfterSeconds;

  factory JoinEmailSent.fromJson(Map<String, dynamic> json) => JoinEmailSent(
        expiresAt: json['expires_at'] as int,
        resendAfterSeconds: json['resend_after_seconds'] as int,
      );
}

/// Somebody who waits to be let in.
class JoinRequest {
  const JoinRequest({
    required this.userId,
    required this.username,
    required this.displayName,
    required this.since,
    required this.expiresAt,
    required this.reasons,
    required this.isTrial,
    required this.invitedBy,
    this.powerfulRole,
    this.canAccept = true,
  });

  final String userId;
  final String username;
  final String displayName;
  final int since;

  /// Null until somebody has saved the join settings for the first time.
  final int? expiresAt;
  final List<JoinReason> reasons;
  final bool isTrial;
  final String? invitedBy;

  /// The highest role they come in with that lets them manage or moderate; show it.
  final String? powerfulRole;

  /// Whether the caller could give that role by hand, without which letting them in is refused.
  final bool canAccept;

  factory JoinRequest.fromJson(Map<String, dynamic> json) => JoinRequest(
        userId: json['user_id'] as String,
        username: json['username'] as String,
        displayName: json['display_name'] as String,
        since: json['since'] as int,
        expiresAt: json['expires_at'] as int?,
        reasons: [
          for (final reason in json['reasons'] as List<dynamic>)
            JoinReason.parse(reason),
        ],
        isTrial: json['is_trial'] as bool? ?? false,
        invitedBy: json['invited_by'] as String?,
        powerfulRole: json['powerful_role'] as String?,
        canAccept: json['can_accept'] as bool? ?? true,
      );
}

class JoinRequests {
  const JoinRequests({required this.requests, required this.total, this.next});

  final List<JoinRequest> requests;
  final int total;

  /// For `after`, or null on the last page.
  final String? next;

  factory JoinRequests.fromJson(Map<String, dynamic> json) => JoinRequests(
        requests: [
          for (final request in json['requests'] as List<dynamic>)
            JoinRequest.fromJson(request as Map<String, dynamic>),
        ],
        total: json['total'] as int,
        next: json['next'] as String?,
      );
}

/// Whether people who come back after a ban wait. [auto] is on while anybody may join without an invite.
enum ReturningCheck {
  auto,
  on,
  off;

  static ReturningCheck parse(Object? wire) => values.firstWhere(
        (check) => check.name == wire,
        orElse: () => off,
      );
}

/// The settings behind the steps, for MANAGE_SERVER.
class JoinChecks {
  const JoinChecks({
    required this.approval,
    required this.inviteCounts,
    required this.returning,
    required this.returningActive,
    required this.knownAccount,
    required this.knownAccountAvailable,
    required this.email,
    required this.emailAvailable,
    this.emailFailing = false,
  });

  final bool approval;
  final bool inviteCounts;
  final ReturningCheck returning;
  final bool returningActive;
  final bool knownAccount;
  final bool knownAccountAvailable;
  final bool email;
  final bool emailAvailable;

  /// Whether the mail server takes no mails; one refused recipient is not enough for that.
  final bool emailFailing;

  factory JoinChecks.fromJson(Map<String, dynamic> json) => JoinChecks(
        approval: json['approval'] as bool,
        inviteCounts: json['invite_counts'] as bool,
        returning: ReturningCheck.parse(json['returning']),
        returningActive: json['returning_active'] as bool,
        knownAccount: json['known_account'] as bool,
        knownAccountAvailable: json['known_account_available'] as bool,
        email: json['email'] as bool,
        emailAvailable: json['email_available'] as bool,
        emailFailing: json['email_failing'] as bool? ?? false,
      );
}

List<String> _strings(Object? wire) => switch (wire) {
      final List<dynamic> list => list.whereType<String>().toList(),
      _ => const [],
    };
