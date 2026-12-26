// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
library;

import 'client.dart';
import 'client_transport.dart';
import 'models.dart';

/// "This was me": asking for a copied account without a code. A server that
/// has these routes names [claimRequests] among its capabilities.
extension SlimmApiClaimRequests on SlimmApi {
  Future<MyClaimRequest?> getMyClaimRequest() async {
    final json = await send('GET', '/me/claim-request');
    return MyClaimRequest.fromJson(json as Map<String, dynamic>);
  }

  Future<MyClaimRequest?> askToClaim(String personId) async {
    final body = {'person_id': personId};
    final json = await send('POST', '/me/claim-request', body: body);
    return MyClaimRequest.fromJson(json as Map<String, dynamic>);
  }

  /// Takes a waiting request back, or puts an answered one away.
  Future<void> closeMyClaimRequest() => send('DELETE', '/me/claim-request');

  /// Whom members ask for, for administrators; [after] is the `next` before.
  Future<ClaimRequestPart<ClaimedPerson>> listClaimRequests({
    String? after,
  }) async {
    final json = await send(
      'GET',
      '/claim-requests',
      query: {if (after != null) 'after': after},
    ) as Map<String, dynamic>;
    return ClaimRequestPart([
      for (final person in json['people'] as List)
        ClaimedPerson.fromJson(person as Map<String, dynamic>),
    ], json['next'] as String?);
  }

  /// More of the members who ask for one person.
  Future<ClaimRequestPart<ClaimRequest>> listMembersAskingFor(
    String personId, {
    required String after,
  }) async {
    final json = await send(
      'GET',
      '/claim-requests/people/$personId',
      query: {'after': after},
    );
    return claimRequestsFromJson(json as Map<String, dynamic>);
  }

  /// Answers with the names of roles an administrator still has to give.
  Future<List<String>> answerClaimRequest(
    String id, {
    required bool accept,
    String? password,
  }) async {
    final json = await send(
      'POST',
      '/claim-requests/$id/answer',
      body: {'accept': accept, if (password != null) 'password': password},
    );
    final held = (json as Map<String, dynamic>)['held_back'] as List?;
    return held?.cast<String>() ?? const [];
  }
}
