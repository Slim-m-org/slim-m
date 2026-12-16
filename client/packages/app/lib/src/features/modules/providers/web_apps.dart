// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The web apps a channel offers (decision 0149), with how many play each.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;

import '../../../providers/providers.dart';

/// Every web app [channelId] offers this person, read again each time a surface asks.
final webAppsProvider = FutureProvider.autoDispose
    .family<List<api.WebApp>, String>(
      (ref, channelId) => ref.watch(apiProvider).channelWebApps(channelId),
    );

/// [moduleId]'s entry among [apps], or null when the channel offers none.
api.WebApp? webAppOf(List<api.WebApp> apps, String moduleId) {
  for (final app in apps) {
    if (app.moduleId == moduleId) return app;
  }
  return null;
}

/// "3 playing", "1 playing" or "Nobody playing".
String webAppPlayingWords(int playing) =>
    playing <= 0 ? 'Nobody playing' : '$playing playing';
