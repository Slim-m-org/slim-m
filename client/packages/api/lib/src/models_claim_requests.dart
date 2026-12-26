// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
library;

/// What a server that takes requests for old accounts names in
/// `Version.capabilities`.
const String claimRequests = 'claim_requests';

enum ClaimRequestState {
  waiting,
  accepted,
  declined,

  /// Nobody can become that person any more.
  gone;

  static ClaimRequestState parse(String? wire) =>
      values.where((state) => state.name == wire).firstOrNull ?? gone;
}

/// What the caller asked for with "This was me".
class MyClaimRequest {
  const MyClaimRequest({
    required this.personId,
    required this.displayName,
    required this.state,
    required this.createdAt,
  });

  final String personId;
  final String displayName;
  final ClaimRequestState state;
  final int createdAt;

  /// Null when nothing was asked.
  static MyClaimRequest? fromJson(Map<String, dynamic> json) =>
      switch (json['request']) {
        final Map<String, dynamic> request => MyClaimRequest(
            personId: request['person_id'] as String,
            displayName: request['display_name'] as String,
            state: ClaimRequestState.parse(request['state'] as String?),
            createdAt: request['created_at'] as int? ?? 0,
          ),
        _ => null,
      };
}

/// A member's request that waits for an administrator.
class ClaimRequest {
  const ClaimRequest({
    required this.id,
    required this.memberId,
    required this.memberName,
    required this.memberUsername,
    required this.memberSince,
    this.memberAvatarUpdatedAt,
    required this.personId,
    required this.personName,
    required this.personUsername,
    required this.messages,
    required this.createdAt,
  });

  final String id;
  final String memberId;
  final String memberName;
  final String memberUsername;
  final int memberSince;
  final int? memberAvatarUpdatedAt;
  final String personId;
  final String personName;

  /// Ends in `@discord` or `@slack`.
  final String personUsername;
  final int messages;
  final int createdAt;

  factory ClaimRequest.fromJson(Map<String, dynamic> json) {
    final member = json['member'] as Map<String, dynamic>;
    final person = json['person'] as Map<String, dynamic>;
    return ClaimRequest(
      id: json['id'] as String,
      memberId: member['user_id'] as String,
      memberName: member['display_name'] as String,
      memberUsername: member['username'] as String,
      memberSince: member['created_at'] as int,
      memberAvatarUpdatedAt: member['avatar_updated_at'] as int?,
      personId: person['user_id'] as String,
      personName: person['display_name'] as String,
      personUsername: person['username'] as String,
      messages: person['messages'] as int? ?? 0,
      createdAt: json['created_at'] as int? ?? 0,
    );
  }
}
