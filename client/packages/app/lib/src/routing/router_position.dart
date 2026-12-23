// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Where the router is, for a late answer to tell whether the person has moved on.
library;

import 'package:go_router/go_router.dart';

/// The page on top and the location under it, which differs after `push` as well as `go`.
///
/// A pushed page leaves the router's uri alone, so the uri on its own misses Settings or Unreads opened over a chat.
String routerPosition(GoRouter router) {
  final config = router.routerDelegate.currentConfiguration;
  return '${config.uri}|${config.last.pageKey.value}';
}
