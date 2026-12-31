// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A call page joins its call only for an arrival somebody pressed for in the app. Such a press
/// hands the router a [CallPress] as its `extra`. Everything else carries none, so it shows the
/// page unjoined: browser history, a typed address, a reload, going back, a redirect, and any
/// route added later.
library;

import 'package:flutter/widgets.dart';
import 'package:go_router/go_router.dart';

import 'routes.dart';

/// One press, good for one join.
class CallPress {
  bool _used = false;
}

/// Whether [channelId]'s page was just pressed for. True at most once for each press, so the
/// page built again later (a new layout, a board put away) joins nothing.
bool takeCallPress(BuildContext context, String channelId) {
  final router = GoRouter.maybeOf(context);
  // Only a screen shown on its own, in a test, has no router around it.
  if (router == null) return true;
  // The matched pages keep it: the provider's own value is overwritten once a page has built.
  final shown = router.routerDelegate.currentConfiguration;
  final press = shown.extra;
  if (press is! CallPress || press._used) return false;
  if (channelIdInPath(shown.uri.path) != channelId) return false;
  return press._used = true;
}
