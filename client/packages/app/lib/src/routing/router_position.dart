// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Where the router is, for a late answer to tell whether the person has moved on.
library;

import 'package:go_router/go_router.dart';

import 'routes.dart';

/// The page on top and the location under it, which differs after `push` as well as `go`.
///
/// A pushed page leaves the router's uri alone, so the uri on its own misses Settings or Unreads opened over a chat.
String routerPosition(GoRouter router) {
  final config = router.routerDelegate.currentConfiguration;
  return '${config.uri}|${config.last.pageKey.value}';
}

/// Whether the page on screen is [channelId]'s.
///
/// A pushed page such as Settings leaves the router's own uri at the channel under it, so the page on top is asked for its address.
bool showsChannel(GoRouter router, String channelId) {
  final shown = router.routerDelegate.currentConfiguration;
  if (shown.isEmpty) return false;
  final top = shown.last;
  final uri = top is ImperativeRouteMatch ? top.matches.uri : shown.uri;
  return channelIdInPath(uri.path) == channelId;
}
