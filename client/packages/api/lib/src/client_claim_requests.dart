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

  /// What waits, the oldest first, for administrators.
  Future<List<ClaimRequest>> listClaimRequests() async {
    final json = await send('GET', '/claim-requests');
    return [
      for (final request in json as List)
        ClaimRequest.fromJson(request as Map<String, dynamic>),
    ];
  }

  /// Answers with the names of roles an administrator still has to give.
  Future<List<String>> answerClaimRequest(
    String id, {
    required bool accept,
  }) async {
    final json = await send(
      'POST',
      '/claim-requests/$id/answer',
      body: {'accept': accept},
    );
    final held = (json as Map<String, dynamic>)['held_back'] as List?;
    return held?.cast<String>() ?? const [];
  }
}
