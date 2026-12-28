// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
library;

import 'dart:async';
import 'exceptions.dart';
import 'models.dart';
import 'client.dart';
import 'client_transport.dart';

/// Report triage and invite management: the `moderation` and `invites` tags
/// that filing a report, checking an invite, and redeeming one (all in
/// client.dart) do not cover.
extension SlimmApiModeration on SlimmApi {
  /// Seconds `userId` is still held to the new account limits, or null when
  /// they are not. Requires KICK_MEMBERS.
  Future<int?> newAccountSecondsLeft(String userId) async {
    final json = await send('GET', '/members/$userId/new-account');
    return (json as Map<String, dynamic>)['seconds_left'] as int?;
  }

  /// Lifts the new account limits from one member. Requires KICK_MEMBERS.
  Future<void> liftNewAccountLimits(String userId) async {
    await send('DELETE', '/members/$userId/new-account');
  }

  /// One page of the open moderation queue, oldest first. Requires
  /// MANAGE_MESSAGES.
  ///
  /// The cursor is composite and exclusive: pass the `createdAt` *and* `id` of
  /// the last report already held. Both or neither - `createdAt` is
  /// milliseconds, so reports can share one, and a timestamp-only cursor skips
  /// every remaining member of a tied group a page boundary falls inside.
  ///
  /// Channels the caller cannot moderate are excluded server-side before the
  /// limit, not after it, so a short page means the end of the queue and
  /// nothing else.
  Future<List<Report>> listOpenReports({
    int? after,
    String? afterId,
    int? limit,
  }) async {
    final query = <String, String>{
      if (after != null) 'after': '$after',
      if (afterId != null) 'after_id': afterId,
      if (limit != null) 'limit': '$limit',
    };
    final json = await send(
      'GET',
      '/reports',
      query: query.isEmpty ? null : query,
    );
    return (json as List<dynamic>)
        .map((r) => Report.fromJson(r as Map<String, dynamic>))
        .toList(growable: false);
  }

  /// One page of the merged moderation-history feed: resolved reports and
  /// `moderation_audit_log` entries, newest first. Requires MANAGE_MESSAGES.
  ///
  /// The cursor is composite like [listOpenReports]'s but paged backward:
  /// [after] is the event time of the last item already held (a resolved
  /// report's `resolvedAt`, an audit entry's `createdAt`), [afterKind] is
  /// that item's own [ModerationHistoryItem.cursorKind], and [afterId] is its
  /// [ModerationHistoryItem.id]. All three go together or not at all.
  ///
  /// `rawCount` is how many items the server sent: one of an unknown kind is
  /// left out of `items` but still counts toward a full page.
  Future<({List<ModerationHistoryItem> items, int rawCount})>
      moderationHistoryPage({
    int? after,
    String? afterKind,
    String? afterId,
    int? limit,
  }) async {
    final query = <String, String>{
      if (after != null) 'after': '$after',
      if (afterKind != null) 'after_kind': afterKind,
      if (afterId != null) 'after_id': afterId,
      if (limit != null) 'limit': '$limit',
    };
    final json = await send(
      'GET',
      '/reports/history',
      query: query.isEmpty ? null : query,
    );
    final raw = json as List<dynamic>;
    final items = [
      for (final e in raw)
        if (ModerationHistoryItem.tryFromJson(e as Map<String, dynamic>)
            case final item?)
          item,
    ];
    return (items: items, rawCount: raw.length);
  }

  /// A reporter's own, narrow view of a report they filed: whether it is
  /// still open. No permission is required beyond having filed it - scoped
  /// hard to the caller's own reports server-side, not by anything this
  /// method checks. Throws [NotFoundException] both for an id that never
  /// existed and for one somebody else filed; the two are indistinguishable
  /// by design, so this cannot tell you which.
  Future<MyReportStatus> myReportStatus(String reportId) async {
    final json = await send('GET', '/reports/mine/$reportId');
    return MyReportStatus.fromJson(json as Map<String, dynamic>);
  }

  /// Resolves or dismisses a report. Requires MANAGE_MESSAGES. The close is a
  /// conditional update server-side, so two moderators racing the same
  /// report cannot both win it.
  Future<void> resolveReport({
    required String reportId,
    required ReportResolution resolution,
  }) =>
      send(
        'PATCH',
        '/reports/$reportId',
        body: {'resolution': resolution.wire},
        expectNoContent: true,
      );

  /// Lists one page of invites, newest first; [before] is the code of the
  /// last invite of the previous page. Requires CREATE_INVITE.
  Future<List<Invite>> listInvites({int? limit, String? before}) async {
    final json = await send(
      'GET',
      '/invites',
      query: {
        if (limit != null) 'limit': '$limit',
        if (before != null) 'before': before,
      },
    );
    return (json as List<dynamic>)
        .map((i) => Invite.fromJson(i as Map<String, dynamic>))
        .toList(growable: false);
  }

  /// Creates an invite. Requires CREATE_INVITE. [maxUses] null means
  /// unlimited; [expiresAt] (Unix milliseconds) null means it never expires.
  /// [roleGrant] needs MANAGE_ROLES on top of CREATE_INVITE, and the role's
  /// permissions must already be held by the caller: an invite that grants a
  /// role is role assignment with a delay. [channelId] is the channel bots show
  /// it with, one the caller sees.
  Future<Invite> createInvite({
    int? maxUses,
    int? expiresAt,
    String? roleGrant,
    bool reuse = false,
    bool allowTrial = false,
    String? channelId,
  }) async {
    final json = await send(
      'POST',
      '/invites',
      body: {
        if (maxUses != null) 'max_uses': maxUses,
        if (expiresAt != null) 'expires_at': expiresAt,
        if (roleGrant != null) 'role_grant': roleGrant,
        if (reuse) 'reuse': true,
        if (allowTrial) 'allow_trial': true,
        if (channelId != null) 'channel_id': channelId,
      },
    );
    return Invite.fromJson(json as Map<String, dynamic>);
  }

  /// Revokes an invite. Requires CREATE_INVITE.
  Future<void> revokeInvite(String code) =>
      send('DELETE', '/invites/$code', expectNoContent: true);
}

/// Moderating a member: a timeout that lapses on its own, and a removal that
/// does not.
///
/// Both refuse on yourself, and on a member whose permissions yours do not
/// already contain - the rule standing in for the role hierarchy this product
/// does not have. Neither is something a client should try to pre-empt beyond
/// hiding the control; the server decides.
extension SlimmApiMemberModeration on SlimmApi {
  /// Times a member out for [duration]. Requires KICK_MEMBERS.
  ///
  /// A timeout takes away sending, reacting, attaching and joining or
  /// speaking in voice, and takes away nothing else: they keep reading.
  /// Returns when it lifts, in Unix milliseconds. Re-issuing replaces any
  /// timeout already in force, which is also how one is shortened.
  /// With [onlyIfNone] a member already timed out is left alone and this
  /// throws the server's 409.
  Future<int> timeOutMember({
    required String userId,
    required Duration duration,
    String? reason,
    bool onlyIfNone = false,
  }) async {
    final json = await send(
      'PUT',
      '/members/$userId/timeout',
      body: {
        'duration_seconds': duration.inSeconds,
        if (reason != null) 'reason': reason,
        if (onlyIfNone) 'only_if_none': true,
      },
    );
    return (json as Map<String, dynamic>)['until'] as int;
  }

  /// Lifts a member's timeout. Requires KICK_MEMBERS. Idempotent.
  Future<void> liftMemberTimeout(String userId) => send(
        'DELETE',
        '/members/$userId/timeout',
        expectNoContent: true,
      );

  /// Mutes or deafens a member in every call until both are false again.
  /// Requires KICK_MEMBERS.
  Future<void> setMemberVoiceSilence({
    required String userId,
    required bool muted,
    required bool deafened,
  }) =>
      send(
        'PUT',
        '/members/$userId/voice-silence',
        body: {'muted': muted, 'deafened': deafened},
        expectNoContent: true,
      );

  /// Gives a member or bot a space-local name that every reader sees, leaving
  /// the account's own name alone. Requires KICK_MEMBERS, and refuses the same
  /// targets a timeout does. Decision 0055.
  Future<void> setMemberNickname({
    required String userId,
    required String nickname,
  }) =>
      send(
        'PUT',
        '/members/$userId/nickname',
        body: {'nickname': nickname},
        expectNoContent: true,
      );

  /// Removes a space-local name, so the account's own shows again. Requires
  /// KICK_MEMBERS. Idempotent.
  Future<void> clearMemberNickname(String userId) => send(
        'DELETE',
        '/members/$userId/nickname',
        expectNoContent: true,
      );

  /// Sets your own space-local name. Requires CHANGE_NICKNAME. Decision 0144.
  Future<void> setMyNickname(String nickname) => send(
        'PUT',
        '/me/nickname',
        body: {'nickname': nickname},
        expectNoContent: true,
      );

  /// Removes your own space-local name. Requires CHANGE_NICKNAME. Idempotent.
  Future<void> clearMyNickname() =>
      send('DELETE', '/me/nickname', expectNoContent: true);

  /// Removes a member from the Space, for good (BAN_MEMBERS) or, with
  /// [mayReturn], until they sign in again (KICK_MEMBERS).
  ///
  /// For good revokes their sessions, stops them signing in, revokes invites
  /// they handed out, and drops them from the member list. Everything they
  /// wrote stays, still attributed to them.
  Future<void> removeMember({
    required String userId,
    String? reason,
    bool mayReturn = false,
  }) =>
      send(
        'PUT',
        '/members/$userId/removal',
        body: {
          if (reason != null) 'reason': reason,
          if (mayReturn) 'may_return': true,
        },
        expectNoContent: true,
      );

  /// Lets a removed member back in. Requires BAN_MEMBERS. 404 if they were
  /// not removed, so an undo is distinguishable from a no-op.
  Future<void> restoreMember(String userId) => send(
        'DELETE',
        '/members/$userId/removal',
        expectNoContent: true,
      );

  /// Deletes a member's account outright. Requires ADMINISTRATOR.
  ///
  /// The same thing [deleteAccount] does to your own: personal data purged,
  /// authored content anonymized, the user tombstoned, sessions revoked, and
  /// the username freed. Nothing undoes it, which is why it asks for a
  /// stricter permission than [removeMember] does.
  ///
  /// 400 on yourself, 409 on the last administrator.
  Future<void> deleteMemberAccount(String userId) => send(
        'DELETE',
        '/members/$userId/account',
        expectNoContent: true,
      );

  /// Removes several members at once. Requires BAN_MEMBERS.
  ///
  /// The batch is all or nothing: if any named member sits above the caller's
  /// own permissions, or removing them all would leave the deployment with no
  /// administrator, nothing is removed. Repeated ids count once.
  ///
  /// At most 64 members; a longer list is refused rather than truncated, the
  /// same rule the bulk message delete keeps for its own cap.
  Future<void> bulkRemoveMembers({
    required List<String> userIds,
    String? reason,
  }) =>
      send(
        'POST',
        '/members/bulk-removal',
        body: {
          'user_ids': userIds,
          if (reason != null) 'reason': reason,
        },
        expectNoContent: true,
      );

  /// Times several members out at once. Requires KICK_MEMBERS.
  ///
  /// Every member in one batch comes back at the same moment: the deadline is
  /// computed once server-side rather than per member. All or nothing, and
  /// capped at 64, exactly as [bulkRemoveMembers] is.
  Future<void> bulkTimeoutMembers({
    required List<String> userIds,
    required Duration duration,
    String? reason,
  }) =>
      send(
        'POST',
        '/members/bulk-timeout',
        body: {
          'user_ids': userIds,
          'duration_seconds': duration.inSeconds,
          if (reason != null) 'reason': reason,
        },
        expectNoContent: true,
      );

  /// Every removal in force, newest first. Requires BAN_MEMBERS.
  Future<List<SpaceRemoval>> listRemovedMembers() async {
    final json = await send('GET', '/members/removed');
    return (json as List<dynamic>)
        .map((r) => SpaceRemoval.fromJson(r as Map<String, dynamic>))
        .toList(growable: false);
  }
}
