// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
library;

import 'dart:async';
import 'models.dart';
import 'client.dart';
import 'client_transport.dart';
import 'http_date.dart';

/// A voice channel's call history (decision 0066).
extension SlimmApiVoiceCalls on SlimmApi {
  /// The channel's recent calls, newest first; [limit] is 1 to 30. [before] is
  /// a call's start, to read the calls that began earlier; a server that does
  /// not know it answers with the newest calls again.
  Future<VoiceCallHistory> listVoiceCalls(String channelId,
      {int? limit, int? before}) async {
    DateTime? serverNow;
    final json = await send(
      'GET',
      '/channels/$channelId/voice/calls',
      query: {
        if (limit != null) 'limit': '$limit',
        if (before != null) 'before': '$before',
      },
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
