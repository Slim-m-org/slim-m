// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The Linux pop-out over Flutter's experimental windowing API and GTK.
/// See docs/decisions/0040.
library;

// ignore_for_file: invalid_use_of_internal_member, implementation_imports

import 'dart:async';

import 'package:flutter/src/widgets/_window.dart';
import 'package:flutter/src/widgets/_window_linux.dart';
import 'package:flutter/widgets.dart';
import 'package:slimm_platform/platform.dart'
    show kwinAboveFullScreen, kwinKeepAbove, kwinRemoveAboveFullScreen;

import '../desktop_window_port.dart' show ResizeEdge;
import 'popout_gtk_drag.dart';
import 'popout_shape.dart';
import 'popout_view_focus.dart';
import 'popout_windowing.dart' show PopOutWindowHandle, popOutFullScreenTitle;

const _minSize = Size(240, 160);

/// How long a window must hold still after a side drag, or full screen change,
/// before it takes the video's shape again.
const popOutSettleAfter = Duration(milliseconds: 250);

/// What KWin is asked for on a pop-out's behalf; a seam for tests.
class PopOutKwin {
  const PopOutKwin();

  /// Puts every window titled [title] above full screen ones.
  Future<void> addRule(String title) => kwinAboveFullScreen(title);

  Future<void> removeRule() => kwinRemoveAboveFullScreen();

  Future<void> keepAbove(String title, {required bool above}) =>
      kwinKeepAbove(title, above: above);
}

PopOutWindowHandle openLinuxPopOutWindow({
  required String title,
  required Size size,
  required bool decorated,
  required VoidCallback onCloseRequested,
}) {
  // The public factory has no decorated option; the Linux controller does.
  final controller = RegularWindowControllerLinux(
    owner: WidgetsBinding.instance.windowingOwner as WindowingOwnerLinux,
    size: size,
    decorated: decorated,
    constraints: BoxConstraints(
      minWidth: _minSize.width,
      minHeight: _minSize.height,
    ),
    title: title,
    delegate: _CloseDelegate(onCloseRequested),
  );
  final gtk = GtkWindowDrag(
    controller.windowHandle,
    view: controller.flutterViewHandle,
  );
  if (!decorated) gtk.claimFrame();
  _sharedViewFocus.add(controller, viewId: controller.rootView.viewId);
  return LinuxPopOutWindow(
    controller,
    gtk,
    title: title,
    decorated: decorated,
    viewFocus: _sharedViewFocus,
  );
}

class _CloseDelegate with RegularWindowControllerDelegate {
  _CloseDelegate(this.onCloseRequested);

  final VoidCallback onCloseRequested;

  @override
  void onWindowCloseRequested(RegularWindowController controller) =>
      onCloseRequested();
}

final _sharedViewFocus = PopOutViewFocus();

// The KWin rule is shared by title, so only the last window to close may take it out.
var _openWindows = 0;

/// A pop-out on Linux.
///
/// Full screen is the window manager's own state, which it may also change by
/// itself, so everything that hangs on it follows [RegularWindowController]'s
/// report and never the request.
class LinuxPopOutWindow implements PopOutWindowHandle {
  LinuxPopOutWindow(
    this._controller,
    this._gtk, {
    required String title,
    required bool decorated,
    PopOutKwin kwin = const PopOutKwin(),
    PopOutViewFocus? viewFocus,
  }) : _title = title,
       _decorated = decorated,
       _kwin = kwin,
       _viewFocus = viewFocus {
    _controller.addListener(_onWindowChanged);
    _openWindows++;
  }

  final RegularWindowController _controller;
  final GtkWindowDrag _gtk;
  final String _title;
  final bool _decorated;
  final PopOutKwin _kwin;
  final PopOutViewFocus? _viewFocus;

  /// The picture's shape, and the one the window was last given.
  double? _aspect;
  double? _fitted;
  ResizeEdge? _draggedSide;
  bool _returning = false;
  bool _refilling = false;
  bool _refilled = false;
  bool _destroyed = false;
  Timer? _settle;

  @override
  final ValueNotifier<bool> fullScreen = ValueNotifier(false);

  @override
  Widget host(Widget child) =>
      RegularWindow(controller: _controller, child: child);

  @override
  void destroy() {
    _destroyed = true;
    _settle?.cancel();
    _viewFocus?.remove(_controller);
    _controller.removeListener(_onWindowChanged);
    _gtk.dispose();
    _controller.destroy();
    if (--_openWindows == 0) unawaited(_kwin.removeRule());
  }

  @override
  void beginMove() => _gtk.move();

  @override
  void beginResize(ResizeEdge edge) {
    final aspect = _aspect;
    // An X11 window manager honours the shape itself while it resizes; only Wayland leaves it to GTK.
    if (aspect != null && _gtk.onWayland) {
      _draggedSide = isSideEdge(edge) ? edge : null;
      _gtk.limitShape(
        min: _minSize,
        aspect: _draggedSide == null ? aspect : null,
      );
    }
    _gtk.resize(edge);
  }

  // Nothing says when a compositor's resize ends, so the window settles once its size holds still.
  void _onWindowChanged() {
    _followFullScreen();
    if (_draggedSide == null && !_returning) return;
    _onceSettled(_returning ? _returned : _sideDragged);
  }

  /// Runs [then] after a rest, in place of whatever still waited for one.
  void _onceSettled(VoidCallback then) {
    _settle?.cancel();
    _settle = Timer(popOutSettleAfter, then);
  }

  void _sideDragged() {
    final side = _draggedSide;
    final aspect = _aspect;
    if (side == null || aspect == null) return;
    final now = _gtk.size;
    final next = sizeAfterSideDrag(side, now, aspect: aspect, min: _minSize);
    if (next != now) _gtk.resizeTo(next);
  }

  @override
  void fitAspect(double aspect) {
    _aspect = aspect;
    if (fullScreen.value || _returning) return;
    _fit(aspect);
  }

  void _fit(double aspect) {
    _fitted = aspect;
    _draggedSide = null;
    _gtk.fitAspect(aspect, min: _minSize);
  }

  @override
  void setFullScreen(bool on) {
    // GTK would cut the screen's size down to the picture's shape.
    if (on) {
      _gtk.freeShape(min: _minSize);
    } else if (fullScreen.value) {
      // Or a refill still waiting would ask for full screen again before the leave is reported.
      _settle?.cancel();
      _refilled = true;
    }
    _controller.setFullscreen(on);
    if (!_refilling) return;
    _settle?.cancel();
    _refilling = false;
    _onWindowChanged();
  }

  void _followFullScreen() {
    final now = _controller.isFullscreen;
    if (_refilling || now == fullScreen.value) return;
    _settle?.cancel();
    _draggedSide = null;
    _returning = !now;
    // Told before the title changes: GTK reports a new title at once, which runs this again.
    fullScreen.value = now;
    _controller.setTitle(now ? popOutFullScreenTitle : _title);
    if (now) _entered();
  }

  void _entered() {
    _gtk.freeShape(min: _minSize);
    _onceSettled(_refill);
    _gtk.keepAbove(false);
    if (_gtk.onWayland) {
      unawaited(_kwin.keepAbove(popOutFullScreenTitle, above: false));
    }
  }

  /// Full screen that began outside the app met the shape still held, which
  /// cut it down, and a compositor only hands out the size again to a window
  /// that was out of it for a moment. It is not reported as left meanwhile.
  void _refill() {
    if (_refilled || _gtk.fillsScreen) return;
    _refilled = _refilling = true;
    _controller.setFullscreen(false);
    _onceSettled(() {
      _controller.setFullscreen(true);
      _onceSettled(() {
        _refilling = false;
        _onWindowChanged();
      });
    });
  }

  /// The window manager has put the window back where it was; it is only
  /// resized when the picture took another shape meanwhile.
  void _returned() {
    _returning = false;
    _refilled = false;
    final aspect = _aspect;
    if (aspect != null && aspect != _fitted) {
      _fit(aspect);
    } else if (aspect != null) {
      _gtk.limitShape(min: _minSize, aspect: aspect);
    }
    unawaited(keepAbove());
  }

  @override
  bool get isActivated => !_destroyed && _controller.isActivated;

  @override
  bool get drawsOwnFrame => !_decorated;

  @override
  Future<void> keepAbove() async {
    if (_destroyed || fullScreen.value) return;
    _gtk.keepAbove(true);
    // Keep-above alone sits under a focused full screen game; KWin's layer rule lifts it past one.
    await _kwin.addRule(_title);
    if (_gtk.onWayland) await _kwin.keepAbove(_title, above: true);
  }
}
