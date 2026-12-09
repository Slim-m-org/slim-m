// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
library;

import 'dart:async';
import 'models.dart';
import 'client.dart';
import 'client_transport.dart';
import 'http_date.dart';

/// A voice channel's call history (decision 0066).
extension SlimmApiVoiceCalls on SlimmApi {
  /// The channel's recent calls, newest first; [limit] is 1 to 30.
  Future<VoiceCallHistory> listVoiceCalls(String channelId,
      {int? limit}) async {
    DateTime? serverNow;
    final json = await send(
      'GET',
      '/channels/$channelId/voice/calls',
      query: {if (limit != null) 'limit': '$limit'},
      onHeaders: (headers) => serverNow = parseHttpDate(headers['date']),
    );
    final history = VoiceCallHistory.fromJson(json as Map<String, dynamic>);
    final at = serverNow;
    if (at == null) return history;
    // Measured when the reply landed, so a wrong device clock cancels out of every figure drawn from it.
    return history.withServerClockOffset(
      at.millisecondsSinceEpoch - DateTime.now().millisecondsSinceEpoch,
    );
  }
}
