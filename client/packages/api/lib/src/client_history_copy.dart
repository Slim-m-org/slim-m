// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
library;

import 'client.dart';
import 'client_transport.dart';

/// What a server that says so names in `Version.capabilities`.
const String historyCopy = 'history_copy';

/// Whether what a channel held on Discord is all here, for those who read it.
extension SlimmApiHistoryCopy on SlimmApi {
  /// Whether older messages of [channelId] are still being copied.
  Future<bool> isHistoryCopying(String channelId) async {
    final json = await send('GET', '/channels/$channelId/history-copy');
    return (json as Map<String, dynamic>)['is_copying'] == true;
  }
}
