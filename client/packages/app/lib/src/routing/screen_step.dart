// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The screen on top, as the debug log records it.
library;

import 'package:go_router/go_router.dart';

import 'routes.dart';

/// The route's own pattern, such as `screen /channels/:channelId`, and the
/// settings pane when one is named; ids and query values stay out.
String screenStep(GoRouter router) {
  final shown = router.routerDelegate.currentConfiguration;
  if (shown.isEmpty) return 'screen none';
  final top = shown.last;
  final matches = top is ImperativeRouteMatch ? top.matches : shown;
  final pane = matches.uri.queryParameters[settingsPaneQuery];
  final named = pane != null && RegExp(r'^[a-z-]{1,40}$').hasMatch(pane);
  return 'screen ${matches.fullPath}${named ? ' $pane' : ''}';
}
