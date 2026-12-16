// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Stops every animation in a desktop window nobody can see.
library;

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../providers/app_lifecycle.dart';

/// Turns tickers off below it while the window is minimised or in the tray,
/// since a desktop runner may keep drawing frames then. Pop-out windows mount
/// above it and keep moving. See docs/window-states.md.
class HiddenWindowRest extends ConsumerWidget {
  const HiddenWindowRest({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final mobile = ref.watch(mobileLifecycleHostProvider);
    return TickerMode(
      enabled: mobile || ref.watch(appVisibleProvider),
      child: child,
    );
  }
}
