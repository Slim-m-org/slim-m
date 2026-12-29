// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
library;

import 'dart:async';
import 'client.dart';
import 'client_transport.dart';
import 'models_join_checks.dart';

extension SlimmApiJoinChecks on SlimmApi {
  Future<JoinStatus> joinStatus() async {
    final json = await send('GET', '/join/status');
    return JoinStatus.fromJson(json as Map<String, dynamic>);
  }

  Future<JoinEmailSent> sendJoinEmailCode(String address) async {
    final json = await send('POST', '/join/email', body: {'address': address});
    return JoinEmailSent.fromJson(json as Map<String, dynamic>);
  }

  Future<JoinStatus> confirmJoinEmailCode(String code) async {
    final json =
        await send('POST', '/join/email/confirm', body: {'code': code});
    return JoinStatus.fromJson(json as Map<String, dynamic>);
  }

  /// Requires KICK_MEMBERS.
  Future<JoinRequests> joinRequests({String? after, int? limit}) async {
    final json = await send(
      'GET',
      '/join/requests',
      query: {
        if (after != null) 'after': after,
        if (limit != null) 'limit': '$limit',
      },
    );
    return JoinRequests.fromJson(json as Map<String, dynamic>);
  }

  /// Requires KICK_MEMBERS.
  Future<void> acceptJoinRequest(String userId) => send(
        'POST',
        '/join/requests/$userId/accept',
        expectNoContent: true,
      );

  /// Requires KICK_MEMBERS, and BAN_MEMBERS as well with [ban].
  Future<void> declineJoinRequest(
    String userId, {
    bool ban = false,
    String? reason,
  }) =>
      send(
        'POST',
        '/join/requests/$userId/decline',
        body: {'ban': ban, if (reason != null) 'reason': reason},
        expectNoContent: true,
      );

  /// Requires MANAGE_SERVER.
  Future<JoinChecks> joinChecks() async {
    final json = await send('GET', '/space/join-checks');
    return JoinChecks.fromJson(json as Map<String, dynamic>);
  }

  /// Requires MANAGE_SERVER. What is left out stays as it is.
  Future<JoinChecks> updateJoinChecks({
    bool? approval,
    bool? inviteCounts,
    ReturningCheck? returning,
    bool? knownAccount,
    bool? email,
  }) async {
    final json = await send(
      'PATCH',
      '/space/join-checks',
      body: {
        if (approval != null) 'approval': approval,
        if (inviteCounts != null) 'invite_counts': inviteCounts,
        if (returning != null) 'returning': returning.name,
        if (knownAccount != null) 'known_account': knownAccount,
        if (email != null) 'email': email,
      },
    );
    return JoinChecks.fromJson(json as Map<String, dynamic>);
  }
}
