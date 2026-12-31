// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The way from a button on one settings page to another page or tab.
library;

import 'package:flutter/widgets.dart';

class SettingsPaneOpener extends InheritedWidget {
  const SettingsPaneOpener({
    super.key,
    required this.open,
    required super.child,
  });

  /// Asks about unsaved changes first; false when the person kept them and stayed.
  final Future<bool> Function(String paneId) open;

  static SettingsPaneOpener of(BuildContext context) =>
      context.getInheritedWidgetOfExactType<SettingsPaneOpener>()!;

  @override
  bool updateShouldNotify(SettingsPaneOpener oldWidget) => false;
}
