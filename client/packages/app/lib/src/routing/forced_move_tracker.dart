// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Forgets a forced move once the person leaves the channel it landed them in,
/// so opening that channel again by hand takes the caret.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../features/channels/providers/last_text_channel.dart';
import 'routes.dart';

/// Starts watching every navigation; returns what stops it.
void Function() trackForcedMoves(GoRouter router, ProviderContainer container) {
  var from = router.routeInformationProvider.value.uri.path;
  void onNavigated() {
    final left = from;
    from = router.routeInformationProvider.value.uri.path;
    final forced = container.read(forcedChannelProvider);
    if (forced == null || !_shows(left, forced) || _shows(from, forced)) return;
    container.read(forcedChannelProvider.notifier).state = null;
  }

  router.routeInformationProvider.addListener(onNavigated);
  return () => router.routeInformationProvider.removeListener(onNavigated);
}

bool _shows(String path, String channelId) {
  final channel = Routes.channel(channelId);
  return path == channel || path.startsWith('$channel/');
}
