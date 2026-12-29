// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The Linux pop-out over Flutter's experimental windowing API, and the
/// factory that picks each platform's pop-out.
///
/// Everything else in the app sees [PopOutWindowHandle], so a breaking change
/// in the framework's `_window.dart` lands here and in its Windows half,
/// `popout_windowing_win32.dart`. The API only works when the build injects the
/// `windowing` feature flag; see `linux/flutter/CMakeLists.txt`,
/// `windows/flutter/CMakeLists.txt` and docs/decisions/0040.
library;

// ignore_for_file: invalid_use_of_internal_member, implementation_imports

import 'dart:async';

import 'package:flutter/foundation.dart' show VoidCallback, kIsWeb;
import 'package:flutter/src/foundation/_features.dart' show isWindowingEnabled;
import 'package:flutter/src/widgets/_window.dart';
import 'package:flutter/src/widgets/_window_linux.dart';
import 'package:flutter/widgets.dart';
import 'package:slimm_platform/platform.dart'
    show
        isLinuxHost,
        kwinAboveFullScreen,
        kwinKeepAbove,
        isWindowsHost,
        kwinRemoveAboveFullScreen;

import '../desktop_window_port.dart' show ResizeEdge;
import 'popout_gtk_drag.dart';
import 'popout_shape.dart';
import 'popout_windowing.dart' show PopOutWindowFactory, PopOutWindowHandle;
import 'popout_windowing_win32.dart';

export 'popout_windowing_win32.dart' show claimNativeMainWindow;

/// Null wherever a pop-out cannot be offered: web, macOS, and any build made
/// without the windowing flag. The arguments stand in for the host in tests.
PopOutWindowFactory? nativePopOutWindowFactory({
  bool? windowing,
  bool? linux,
  bool? windows,
}) {
  if (kIsWeb || !(windowing ?? isWindowingEnabled)) return null;
  if (linux ?? isLinuxHost) return _NativePopOutWindow.new;
  if (windows ?? isWindowsHost) return openWin32PopOutWindow;
  return null;
}

const _minSize = Size(240, 160);

/// How long a side drag must hold still before the window takes the video's shape again.
const _settleAfter = Duration(milliseconds: 250);

// The KWin rule is shared by title, so only the last window to close may take it out.
var _openWindows = 0;

class _NativePopOutWindow
    with RegularWindowControllerDelegate
    implements PopOutWindowHandle {
  _NativePopOutWindow({
    required String title,
    required Size size,
    required bool decorated,
    required this.onCloseRequested,
  }) : _title = title,
       _decorated = decorated {
    // The public factory has no decorated option; the Linux controller does.
    _controller = RegularWindowControllerLinux(
      owner: WidgetsBinding.instance.windowingOwner as WindowingOwnerLinux,
      size: size,
      decorated: decorated,
      constraints: BoxConstraints(
        minWidth: _minSize.width,
        minHeight: _minSize.height,
      ),
      title: title,
      delegate: this,
    );
    if (!decorated) _drag.claimFrame();
    _controller.addListener(_onWindowChanged);
    _openWindows++;
  }

  final VoidCallback onCloseRequested;
  final String _title;
  final bool _decorated;
  late final RegularWindowControllerLinux _controller;
  late final _drag = GtkWindowDrag(_controller.windowHandle);
  double? _aspect;
  ResizeEdge? _draggedSide;
  Timer? _settle;

  @override
  void onWindowCloseRequested(RegularWindowController controller) =>
      onCloseRequested();

  @override
  Widget host(Widget child) =>
      RegularWindow(controller: _controller, child: child);

  @override
  void destroy() {
    _settle?.cancel();
    _controller.removeListener(_onWindowChanged);
    _controller.destroy();
    if (--_openWindows == 0) unawaited(kwinRemoveAboveFullScreen());
  }

  @override
  void beginMove() => _drag.move();

  @override
  void beginResize(ResizeEdge edge) {
    final aspect = _aspect;
    // An X11 window manager honours the shape itself while it resizes; only Wayland leaves it to GTK.
    if (aspect != null && _drag.onWayland) {
      _draggedSide = isSideEdge(edge) ? edge : null;
      _drag.limitShape(
        min: _minSize,
        aspect: _draggedSide == null ? aspect : null,
      );
    }
    _drag.resize(edge);
  }

  // Nothing says when a compositor's resize ends, so the window settles once its size holds still.
  void _onWindowChanged() {
    if (_draggedSide == null) return;
    _settle?.cancel();
    _settle = Timer(_settleAfter, () {
      final side = _draggedSide;
      final aspect = _aspect;
      if (side == null || aspect == null) return;
      final now = _drag.size;
      final next = sizeAfterSideDrag(side, now, aspect: aspect, min: _minSize);
      if (next != now) _drag.resizeTo(next);
    });
  }

  @override
  void fitAspect(double aspect) {
    _aspect = aspect;
    _draggedSide = null;
    _drag.fitAspect(aspect, min: _minSize);
  }

  @override
  bool get isActivated => _controller.isActivated;

  @override
  bool get drawsOwnFrame => !_decorated;

  @override
  Future<void> keepAbove() async {
    _drag.keepAbove();
    // Keep-above alone sits under a focused full screen game; KWin's layer rule lifts it past one.
    await kwinAboveFullScreen(_title);
    if (_drag.onWayland) await kwinKeepAbove(_title);
  }
}
