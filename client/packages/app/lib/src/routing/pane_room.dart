// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// How the panes make room for each other (desktop-vs-mobile.md, "When the
/// panes do not all fit").
///
/// The middle never gets narrower than it can draw. When it would, the member
/// list gives way first, then the call's chat or details, and nothing the
/// person opened is written over: a wider window brings it back.
library;

import 'package:flutter/widgets.dart';

import 'breakpoints.dart';

/// The narrowest a call stage draws its dock's mute, deafen, camera, share and hang up in one row.
const double kMinCallWidth = kMinTranscriptWidth;

/// The narrowest middle that holds a call or a board with its chat or details docked beside it.
const double kMinCallWithSidePaneWidth = kMinCallWidth + kThreadPaneWidth;

/// The width the conversation pane has, a dragged rail and every docked pane
/// already taken off.
class PaneRoom extends InheritedWidget {
  const PaneRoom({required this.width, required super.child, super.key});

  final double width;

  /// Whether a call's or a board's side pane docks here; without a measured pane, judged from the window.
  static bool sidePaneDocks(BuildContext context) {
    final room = context.dependOnInheritedWidgetOfExactType<PaneRoom>();
    if (room != null) return _holdsSidePane(room.width);
    final width = MediaQuery.sizeOf(context).width;
    return LayoutClass.fromWidth(width).fitsThreadPane(width);
  }

  // Readers only ask yes or no, so a drag does not rebuild the call every frame.
  @override
  bool updateShouldNotify(PaneRoom old) =>
      _holdsSidePane(old.width) != _holdsSidePane(width);

  static bool _holdsSidePane(double width) =>
      width >= kMinCallWithSidePaneWidth;
}

/// The width the shell knows the conversation pane settles at, so a rail still moving decides nothing.
class SettledPaneWidth extends InheritedWidget {
  const SettledPaneWidth({
    required this.width,
    required super.child,
    super.key,
  });

  final double width;

  static double? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<SettledPaneWidth>()?.width;

  @override
  bool updateShouldNotify(SettledPaneWidth old) => old.width != width;
}

/// What the shell decided about the member list, for the headers and boards under it.
class MemberRoom extends InheritedWidget {
  const MemberRoom({
    required this.docks,
    required this.fitsAlone,
    required super.child,
    super.key,
  });

  /// Whether the list docks beside everything else that is open.
  final bool docks;

  /// Whether it would dock with the board's chat closed.
  final bool fitsAlone;

  static MemberRoom? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<MemberRoom>();

  @override
  bool updateShouldNotify(MemberRoom old) =>
      old.docks != docks || old.fitsAlone != fitsAlone;
}
