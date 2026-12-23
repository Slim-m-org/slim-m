// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Turns each navigation that asks to read a channel's chat into a bump of that channel's arrival counter.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../features/canvas/providers/canvas_channel_chat_open.dart';
import 'routes.dart';

/// Starts bumping the arrival counter on every such navigation, even to the location already shown; returns what stops it.
void Function() trackChatArrivals(
  GoRouter router,
  ProviderContainer container,
) {
  void onNavigated() {
    final channelId = Routes.chatArrivalChannel(
      router.routeInformationProvider.value.uri,
    );
    if (channelId == null) return;
    container.read(canvasChatArrivalProvider(channelId).notifier).state++;
  }

  router.routeInformationProvider.addListener(onNavigated);
  return () => router.routeInformationProvider.removeListener(onNavigated);
}
