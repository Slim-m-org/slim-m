// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
library;

import 'client.dart';
import 'client_transport.dart';
import 'models.dart';

/// Taking over an account copied from Discord with a one-time code, for
/// somebody who cannot or will not link their Discord account. A server that
/// has these routes names [discordClaimCodes] among its capabilities.
extension SlimmApiDiscordClaims on SlimmApi {
  /// A code for the copied person [userId], for administrators. The code from
  /// before stops working.
  Future<ResetCodeIssued> issueDiscordClaimCode(
    String userId, {
    required String password,
  }) async {
    final json = await send(
      'POST',
      '/discord-import/people/$userId/claim-code',
      body: {'password': password},
    );
    return ResetCodeIssued.fromJson(json as Map<String, dynamic>);
  }

  /// Whose account [code] was issued for, without using it up.
  Future<DiscordClaimPreview> lookUpDiscordClaim(String code) async {
    final json = await send(
      'POST',
      '/me/discord-claim/preview',
      body: {'code': code},
    );
    return DiscordClaimPreview.fromJson(json as Map<String, dynamic>);
  }

  /// Makes the caller the person behind the account [code] was issued for.
  Future<DiscordClaim> claimDiscordPerson(String code) async {
    final json = await send('POST', '/me/discord-claim', body: {'code': code});
    return DiscordClaim.fromJson(json as Map<String, dynamic>);
  }
}
