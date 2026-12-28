// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Where a menu item does its work once its menu has closed.
///
/// A phone menu is a sheet on the root navigator, so a window can widen under it
/// and swap the layout, unmounting the row or button that opened it. Its context
/// and its `ref` die with it, and an item pressed afterwards did nothing.
library;

import 'package:flutter/widgets.dart';

/// A context that outlives [opener]: the root navigator's overlay.
///
/// It finds the container, the router and the navigator, so sheets, dialogs and
/// navigation work from it. Take it while [opener] is still mounted, before an
/// item is pressed; pair it with `ProviderScope.containerOf`, never a `ref`.
BuildContext menuHostContext(BuildContext opener) =>
    Navigator.of(opener, rootNavigator: true).overlay!.context;
