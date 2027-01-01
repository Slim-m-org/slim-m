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

  /// What was pressed for ended before its page joined, so the page joins nothing.
  bool isOver = false;
}

/// The press [channelId]'s page was just opened by, or null. Handed out at most once, so the
/// page built again later (a new layout, a board put away) joins nothing.
CallPress? takeCallPress(BuildContext context, String channelId) {
  final router = GoRouter.maybeOf(context);
  // Only a screen shown on its own, in a test, has no router around it.
  if (router == null) return CallPress();
  // The matched pages keep it: the provider's own value is overwritten once a page has built.
  final shown = router.routerDelegate.currentConfiguration;
  final press = shown.extra;
  if (press is! CallPress || press._used) return null;
  if (channelIdInPath(shown.uri.path) != channelId) return null;
  return press.._used = true;
}
