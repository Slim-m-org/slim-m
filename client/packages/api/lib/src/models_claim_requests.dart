// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
library;

import 'models_discord_import.dart' show ImportOrigin;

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

/// A Discord server or Slack workspace this Space was copied from.
class OldPlace {
  const OldPlace({
    required this.origin,
    this.name,
    this.isClaimed = false,
    this.messages,
  });

  final ImportOrigin origin;

  /// What it was called there; null when that is not known.
  final String? name;

  /// Whether the caller is somebody from there.
  final bool isClaimed;

  /// What became the caller's when they claimed it; null when nobody counted.
  final int? messages;

  static OldPlace fromJson(Map<String, dynamic> json) {
    final claimed = json['claimed'] as Map<String, dynamic>?;
    final name = (json['name'] as String? ?? '').trim();
    return OldPlace(
      origin: ImportOrigin.parse(json['service']),
      name: name.isEmpty ? null : name,
      isClaimed: claimed != null,
      messages: claimed?['messages'] as int?,
    );
  }
}

/// What the caller is told about old accounts here: their own request, and
/// where people who can still be claimed were copied from.
class MyClaims {
  const MyClaims({this.request, this.claimableFrom, this.copiedFrom});

  final MyClaimRequest? request;

  /// Empty when nobody is left to claim; null from a server that does not say.
  final Set<ImportOrigin>? claimableFrom;

  /// Null from a server that does not say.
  final List<OldPlace>? copiedFrom;

  static MyClaims fromJson(Map<String, dynamic> json) => MyClaims(
        request: MyClaimRequest.fromJson(json),
        claimableFrom: switch (json['claimable_from']) {
          final List<dynamic> from => from.map(ImportOrigin.parse).toSet(),
          _ => null,
        },
        copiedFrom: switch (json['copied_from']) {
          final List<dynamic> places => [
              for (final place in places)
                OldPlace.fromJson(place as Map<String, dynamic>),
            ],
          _ => null,
        },
      );
}

/// What a yes to the caller's own request takes beyond their rights.
enum ClaimRequestNeeds {
  password,
  anotherAdministrator;

  static ClaimRequestNeeds? parse(String? wire) => switch (wire) {
        'password' => password,
        'another_administrator' => anotherAdministrator,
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
    this.needs,
    required this.createdAt,
  });

  final String id;
  final String memberId;
  final String memberName;
  final String memberUsername;
  final int memberSince;
  final int? memberAvatarUpdatedAt;

  /// Set on the caller's own request only.
  final ClaimRequestNeeds? needs;
  final int createdAt;

  factory ClaimRequest.fromJson(Map<String, dynamic> json) {
    final member = json['member'] as Map<String, dynamic>;
    return ClaimRequest(
      id: json['id'] as String,
      memberId: member['user_id'] as String,
      memberName: member['display_name'] as String,
      memberUsername: member['username'] as String,
      memberSince: member['created_at'] as int,
      memberAvatarUpdatedAt: member['avatar_updated_at'] as int?,
      needs: ClaimRequestNeeds.parse(json['needs'] as String?),
      createdAt: json['created_at'] as int? ?? 0,
    );
  }
}

/// A part of a longer list; [next] asks for the one after it, null at the end.
class ClaimRequestPart<T> {
  const ClaimRequestPart(this.items, this.next);

  final List<T> items;
  final String? next;

  /// This part with the one after it.
  ClaimRequestPart<T> followedBy(ClaimRequestPart<T> more) =>
      ClaimRequestPart([...items, ...more.items], more.next);
}

ClaimRequestPart<ClaimRequest> claimRequestsFromJson(
  Map<String, dynamic> json,
) =>
    ClaimRequestPart([
      for (final request in json['requests'] as List)
        ClaimRequest.fromJson(request as Map<String, dynamic>),
    ], json['next'] as String?);

/// A copied person and the members who say they were them.
class ClaimedPerson {
  const ClaimedPerson({
    required this.id,
    required this.name,
    required this.username,
    required this.messages,
    required this.waiting,
    required this.requests,
  });

  final String id;

  /// What they were called there, also while names are hidden here.
  final String name;

  /// Ends in `@discord` or `@slack`.
  final String username;
  final int messages;

  /// All who ask, loaded or not.
  final int waiting;
  final ClaimRequestPart<ClaimRequest> requests;

  ClaimedPerson withRequests(ClaimRequestPart<ClaimRequest> requests) =>
      ClaimedPerson(
        id: id,
        name: name,
        username: username,
        messages: messages,
        waiting: waiting,
        requests: requests,
      );

  factory ClaimedPerson.fromJson(Map<String, dynamic> json) {
    final person = json['person'] as Map<String, dynamic>;
    return ClaimedPerson(
      id: person['user_id'] as String,
      name: person['display_name'] as String,
      username: person['username'] as String,
      messages: person['messages'] as int? ?? 0,
      waiting: json['waiting'] as int? ?? 0,
      requests: claimRequestsFromJson(json),
    );
  }
}
