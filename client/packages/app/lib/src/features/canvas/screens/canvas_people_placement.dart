// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Where the facepile sits: in the bar when the bar shows at pointer width, else in the board's readout.
library;

import 'package:flutter/widgets.dart';

/// Tells the board's readout that the bar already carries the facepile, so it leaves it out.
class CanvasPeopleInBar extends InheritedWidget {
  const CanvasPeopleInBar({
    super.key,
    required this.inBar,
    required super.child,
  });

  final bool inBar;

  static bool of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<CanvasPeopleInBar>()?.inBar ??
      false;

  @override
  bool updateShouldNotify(CanvasPeopleInBar oldWidget) =>
      inBar != oldWidget.inBar;
}

/// The pane width from which the header holds the facepile beside its actions.
const canvasBarFacepileMinWidth = 640.0;

/// [CanvasPeopleInBar] for a header that is [barShown] and wide enough; a narrow pane gives the facepile back to the board's readout.
class CanvasPeopleInBarFor extends StatelessWidget {
  const CanvasPeopleInBarFor({
    super.key,
    required this.barShown,
    required this.child,
  });

  final bool barShown;
  final Widget child;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, room) => CanvasPeopleInBar(
      inBar: barShown && room.maxWidth >= canvasBarFacepileMinWidth,
      child: child,
    ),
  );
}
