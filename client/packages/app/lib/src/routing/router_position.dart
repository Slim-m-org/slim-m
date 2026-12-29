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

/// The channel id in [path], or null when [path] is not a channel route.
///
/// Only the first segment: `/channels/<channel>/m/<message>` is that channel.
String? channelIdInPath(String path) {
  const prefix = '${Routes.channels}/';
  if (!path.startsWith(prefix)) return null;
  final id = path.substring(prefix.length).split('/').first;
  return id.isEmpty ? null : id;
}

/// The channel the page on top shows; a page pushed over a channel, such as Settings, shows none.
String? channelOnTop(GoRouter router) {
  final shown = router.routerDelegate.currentConfiguration;
  if (shown.isEmpty) return null;
  final top = shown.last;
  final uri = top is ImperativeRouteMatch ? top.matches.uri : shown.uri;
  return channelIdInPath(uri.path);
}
