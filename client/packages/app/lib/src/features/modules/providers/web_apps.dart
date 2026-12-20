// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The web apps a channel offers (decision 0149), with how many play each.
library;

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;

import '../../../providers/app_lifecycle.dart';
import '../../../providers/providers.dart';

/// How often the counts are read again while a card or the play page is shown.
const webAppsRefreshEvery = Duration(seconds: 15);

/// How long after a page opens or closes the server's count has followed it.
const webAppSeatSettles = Duration(seconds: 2);

/// Every web app [channelId] offers this person. One read serves every card
/// and the play page; it repeats slowly while any is mounted and the window
/// is seen, and stops with the last of them.
final webAppsProvider = FutureProvider.autoDispose
    .family<List<api.WebApp>, String>((ref, channelId) {
      final timer = Timer.periodic(webAppsRefreshEvery, (_) {
        if (ref.read(appVisibleProvider)) ref.invalidateSelf();
      });
      ref.onDispose(timer.cancel);
      return ref.watch(apiProvider).channelWebApps(channelId);
    });

/// Asks for a seat in a web app's room; it is a new function when the account or server changes.
typedef WebAppSessionOpener =
    Future<api.WebAppSession> Function(String channelId, String moduleId);

final webAppSessionOpenerProvider = Provider<WebAppSessionOpener>(
  (ref) => ref.watch(apiProvider).openWebAppSession,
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

/// "Playing for 12 min" while a session is live, "Ended, played 12 min" once it
/// has, or null when the server has no session to report.
String? webAppTimeWords(api.WebApp app, DateTime now) {
  final started = app.startedAtMs;
  if (started == null) return null;
  final ended = app.lastEndedAtMs;
  if (app.playing > 0) {
    final minutes = (now.millisecondsSinceEpoch - started) ~/ 60000;
    return minutes < 1 ? 'Just started' : 'Playing for $minutes min';
  }
  if (ended == null) return null;
  final minutes = (ended - started) ~/ 60000;
  return minutes < 1
      ? 'Ended, played under a minute'
      : 'Ended, played $minutes min';
}
