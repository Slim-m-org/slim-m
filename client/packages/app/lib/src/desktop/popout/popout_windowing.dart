// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The pop-out window as the rest of the app sees it. The native side, which
/// touches Flutter's experimental windowing API, is chosen by conditional
/// export: it pulls in `dart:ffi` through the Linux controller, which a web
/// build cannot compile, so web gets a factory that always says no.
/// See docs/decisions/0040.
library;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/widgets.dart';

import '../desktop_window_port.dart' show ResizeEdge;

export 'popout_windowing_none.dart'
    if (dart.library.ffi) 'popout_windowing_native.dart';

/// A native window whose content is built in the main engine's widget tree.
abstract interface class PopOutWindowHandle {
  /// The view to hand `ViewAnchor`, rendering [child] in this window.
  Widget host(Widget child);

  void destroy();

  /// Hands the pointer to the window manager to move the window; only an
  /// undecorated window needs it, since a decorated one has its own title bar.
  void beginMove();

  void beginResize(ResizeEdge edge);

  /// Holds the window to [aspect] (width over height) through every resize, so the picture fills it with no bars.
  void fitAspect(double aspect);

  /// Whether the window fills its screen now; it changes when the window has, also when the window manager did it.
  ValueListenable<bool> get fullScreen;

  /// Asks for the screen the window is on, or for its former place, size and shape back.
  void setFullScreen(bool on);

  /// Keeps the window above every other one, as a pop-out should stay in view.
  /// A full screen one is left out until it is back, or no other window could be brought in front of it.
  Future<void> keepAbove();

  /// Whether this window has the keyboard focus, which the main window's own events never say.
  bool get isActivated;

  /// Whether the app draws the move area, resize edges and close button, because the OS draws none.
  bool get drawsOwnFrame;
}

/// The pop-out's own window title, distinct from the main window's, so a window manager script can find it.
const popOutWindowTitle = 'slim-m pop-out';

/// Its title while full screen, so that KWin's keep-above rule, which goes by title, lets go of this one alone.
const popOutFullScreenTitle = 'slim-m pop-out, full screen';

/// The main window where the app, not the runner, creates it: Windows, since
/// Flutter's windowing there renders only windows made from Dart.
abstract interface class NativeMainWindow {
  /// What the window's close button and Alt+F4 do; until set, they quit.
  set onCloseRequested(VoidCallback? handler);

  /// Shows the window the runner holds hidden from its first frame, on the
  /// next frame drawn.
  Future<void> reveal();

  /// What the window shows where a resize has exposed an area Flutter has not
  /// drawn yet, as 0xAARRGGBB; Windows shows white there otherwise.
  Future<void> setBackground(int argb);
}

typedef PopOutWindowFactory =
    PopOutWindowHandle Function({
      required String title,
      required Size size,
      required bool decorated,
      required VoidCallback onCloseRequested,
    });
