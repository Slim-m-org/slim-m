// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Windows' half of the experimental windowing API: the main window and the
/// pop-out. The engine there renders only windows made from Dart, so the
/// runner leaves the main one to [claimNativeMainWindow] too; see
/// `windows/runner/main_window.h` and docs/decisions/0040.
library;

// ignore_for_file: invalid_use_of_internal_member, implementation_imports

import 'dart:async';
import 'dart:ffi' as ffi;
import 'dart:math' as math;
import 'dart:ui' show AppExitType;

import 'package:flutter/foundation.dart'
    show ValueNotifier, VoidCallback, kIsWeb;
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:flutter/src/foundation/_features.dart' show isWindowingEnabled;
import 'package:flutter/src/widgets/_window.dart';
import 'package:flutter/src/widgets/_window_win32.dart';
import 'package:flutter/widgets.dart';
import 'package:slimm_api/api.dart' show AppLog, LogTag;
import 'package:slimm_platform/platform.dart' show isWindowsHost;

import '../desktop_window_port.dart' show ResizeEdge;
import 'popout_windowing.dart' show NativeMainWindow, PopOutWindowHandle;

/// user32's `SetWindowPos`.
typedef SetWindowPos =
    int Function(
      HWND window,
      HWND insertAfter,
      int x,
      int y,
      int width,
      int height,
      int flags,
    );

SetWindowPos _user32SetWindowPos() =>
    ffi.DynamicLibrary.open('user32.dll').lookupFunction<
      ffi.Int32 Function(
        HWND,
        HWND,
        ffi.Int32,
        ffi.Int32,
        ffi.Int32,
        ffi.Int32,
        ffi.Uint32,
      ),
      SetWindowPos
    >('SetWindowPos');

/// user32's `GetDpiForWindow`, 96 being a scale of one.
typedef DpiForWindow = int Function(HWND window);

int _user32DpiForWindow(HWND window) => ffi.DynamicLibrary.open('user32.dll')
    .lookupFunction<ffi.Uint32 Function(HWND), DpiForWindow>(
      'GetDpiForWindow',
    )(window);

/// Starts the OS's own move or resize loop on a window, as dragging its title
/// bar or border would: user32's `ReleaseCapture` then a posted `WM_SYSCOMMAND`.
typedef SysCommand = void Function(HWND window, int command);

void _user32SysCommand(HWND window, int command) {
  final user32 = ffi.DynamicLibrary.open('user32.dll');
  user32.lookupFunction<ffi.Int32 Function(), int Function()>(
    'ReleaseCapture',
  )();
  user32.lookupFunction<
    ffi.Int32 Function(HWND, ffi.Uint32, ffi.UintPtr, ffi.IntPtr),
    int Function(HWND, int, int, int)
  >('PostMessageW')(window, _wmSysCommand, command, 0);
}

const _wmSysCommand = 0x0112;

/// `SC_MOVE | HTCAPTION`: a move that follows the cursor from where it is.
const scDragMove = 0xF012;

/// `SC_SIZE | WMSZ_*` for each edge.
int scDragSize(ResizeEdge edge) =>
    0xF000 +
    switch (edge) {
      ResizeEdge.left => 1,
      ResizeEdge.right => 2,
      ResizeEdge.top => 3,
      ResizeEdge.topLeft => 4,
      ResizeEdge.topRight => 5,
      ResizeEdge.bottom => 6,
      ResizeEdge.bottomLeft => 7,
      ResizeEdge.bottomRight => 8,
    };

/// SWP_NOSIZE | SWP_NOMOVE | SWP_NOZORDER | SWP_NOACTIVATE | SWP_FRAMECHANGED:
/// asks the window to measure its frame again, which the runner reports as none.
const swpFrameChanged = 0x0001 | 0x0002 | 0x0004 | 0x0010 | 0x0020;

/// `HWND_TOPMOST`, which is `(HWND)-1`, and `HWND_NOTOPMOST`, `(HWND)-2`.
final hwndTopmost = HWND.fromAddress(-1);
final hwndNotTopmost = HWND.fromAddress(-2);

/// SWP_NOSIZE | SWP_NOMOVE | SWP_NOACTIVATE: change the z-order only.
const swpZOrderOnly = 0x0001 | 0x0002 | 0x0010;

/// SWP_NOMOVE | SWP_NOZORDER | SWP_NOACTIVATE: change the size only.
const swpSizeOnly = 0x0002 | 0x0004 | 0x0010;

const _minSize = Size(240, 160);

const _mainWindowChannel = MethodChannel('top.npcserver.slimm/main_window');

/// The runner's window had this size and title before Dart made it.
const _mainWindowSize = Size(1280, 720);
const _mainWindowTitle = 'slim-m';

/// Creates the main window and lets the runner register the plugins against
/// it; null wherever the runner makes the main window itself. Runs first in
/// `main`, since no plugin answers before it returns.
Future<NativeMainWindow?> claimNativeMainWindow() async {
  if (kIsWeb || !isWindowingEnabled || !isWindowsHost) return null;
  final window = _Win32MainWindow();
  await _mainWindowChannel.invokeMethod<void>('ready');
  return window;
}

class _Win32MainWindow
    with RegularWindowControllerDelegate
    implements NativeMainWindow {
  _Win32MainWindow() {
    _controller = RegularWindowControllerWin32(
      owner: WidgetsBinding.instance.windowingOwner as WindowingOwnerWin32,
      delegate: this,
      size: _mainWindowSize,
      title: _mainWindowTitle,
      resizable: true,
    );
    // runApp draws into the implicit view, so the main window must be it.
    assert(
      _controller.rootView ==
          WidgetsBinding.instance.platformDispatcher.implicitView,
    );
  }

  late final RegularWindowControllerWin32 _controller;

  @override
  VoidCallback? onCloseRequested;

  @override
  Future<void> setBackground(int argb) =>
      _mainWindowChannel.invokeMethod<void>('background', argb);

  /// The runner shows the window on the next drawn frame, so one is asked for.
  @override
  Future<void> reveal() async {
    await _mainWindowChannel.invokeMethod<void>('reveal');
    SchedulerBinding.instance.scheduleForcedFrame();
  }

  @override
  void onWindowCloseRequested(RegularWindowController controller) {
    final handler = onCloseRequested;
    if (handler != null) return handler();
    unawaited(ServicesBinding.instance.exitApplication(AppExitType.required));
  }
}

/// The [PopOutWindowFactory] for Windows. The Win32 controller has no
/// undecorated window, so the runner takes the title bar away instead
/// (`popout_window_proc.cpp`) and keeps the minimum size; the view draws the
/// drag surface, edges and close, as on Linux. [decorated] is ignored.
PopOutWindowHandle openWin32PopOutWindow({
  required String title,
  required Size size,
  required bool decorated,
  required VoidCallback onCloseRequested,
}) {
  final delegate = _CloseDelegate(onCloseRequested);
  final controller = RegularWindowControllerWin32(
    owner: WidgetsBinding.instance.windowingOwner as WindowingOwnerWin32,
    delegate: delegate,
    size: size,
    title: title,
    resizable: true,
  );
  AppLog.debug(
    LogTag.platform,
    'Pop-out opened: view ${controller.rootView.viewId}, phase '
    '${SchedulerBinding.instance.schedulerPhase.name}',
  );
  return Win32PopOutWindow(
    controller,
    windowHandle: () => controller.windowHandle,
  )..claimFrame();
}

class _CloseDelegate with RegularWindowControllerDelegate {
  _CloseDelegate(this.onCloseRequested);

  final VoidCallback onCloseRequested;

  @override
  void onWindowCloseRequested(RegularWindowController controller) =>
      onCloseRequested();
}

/// A pop-out on Windows; [windowHandle], [setWindowPos] and [dpiForWindow] are
/// seams for tests.
class Win32PopOutWindow implements PopOutWindowHandle {
  Win32PopOutWindow(
    this._controller, {
    required HWND Function() windowHandle,
    SetWindowPos? setWindowPos,
    DpiForWindow dpiForWindow = _user32DpiForWindow,
    SysCommand sysCommand = _user32SysCommand,
    void Function(VoidCallback) defer = Timer.run,
  }) : _windowHandle = windowHandle,
       _setWindowPos = setWindowPos,
       _dpiForWindow = dpiForWindow,
       _sysCommand = sysCommand,
       _defer = defer;

  final RegularWindowController _controller;
  final HWND Function() _windowHandle;
  final void Function(VoidCallback) _defer;
  SetWindowPos? _setWindowPos;
  final DpiForWindow _dpiForWindow;
  final SysCommand _sysCommand;
  double? _aspect;
  bool _destroyed = false;
  bool _sizing = false;

  /// The picture's shape when full screen began.
  double? _aspectBefore;

  @override
  final ValueNotifier<bool> fullScreen = ValueNotifier(false);

  @override
  Widget host(Widget child) =>
      RegularWindow(controller: _controller, child: child);

  @override
  void destroy() {
    _destroyed = true;
    if (!_sizing) _controller.destroy();
  }

  /// Windows runs other Dart code while it sizes a view, which may close this
  /// window; the engine is still using it then, so it goes once [resize] is over.
  void _whileSizing(VoidCallback resize) {
    final within = _sizing;
    _sizing = true;
    resize();
    _sizing = within;
    if (_destroyed && !within) _controller.destroy();
  }

  /// Has the runner drop the OS title bar the window was created with, once
  /// the window exists.
  void claimFrame() => _defer(() {
    if (_destroyed) return;
    _whileSizing(() => _position(flags: swpFrameChanged));
  });

  @override
  void beginMove() => _sysCommand(_windowHandle(), scDragMove);

  @override
  void beginResize(ResizeEdge edge) =>
      _sysCommand(_windowHandle(), scDragSize(edge));

  /// Win32 has no aspect hint like GTK's, so the height is matched to the
  /// width once for each new shape; a user's own resize is left alone. The
  /// resize waits for the frame that reported the shape to end, since Windows
  /// sizes a view by waiting on a frame of the new size.
  @override
  void fitAspect(double aspect) {
    if (!aspect.isFinite || aspect <= 0) return;
    final last = _aspect;
    if (last != null && (aspect - last).abs() < last * 0.01) return;
    _aspect = aspect;
    _defer(() {
      if (_destroyed || fullScreen.value) return;
      _whileSizing(_fit);
    });
  }

  /// Not through the controller's own `setSize`, which adds the frame this
  /// window does not have and measures in the primary screen's scale.
  void _fit() {
    final width = _controller.contentSize.width;
    final height = math.max(width / _aspect!, _minSize.height);
    final scale = _dpiForWindow(_windowHandle()) / 96;
    _position(
      width: (width * scale).round(),
      height: (height * scale).round(),
      flags: swpSizeOnly,
    );
  }

  /// The engine keeps the window's place itself and only its own calls change
  /// the state: the runner keeps every other one off a full screen pop-out
  /// (`popout_window_proc.cpp`). It waits for a frame, as [fitAspect] does.
  @override
  void setFullScreen(bool on) => _defer(() {
    if (_destroyed || _controller.isFullscreen == on) return;
    if (on) _aspectBefore = _aspect;
    _whileSizing(() {
      _controller.setFullscreen(on);
      if (!on && !_destroyed && _aspect != _aspectBefore) _fit();
    });
    if (_destroyed) return;
    fullScreen.value = _controller.isFullscreen;
    _stack(fullScreen.value ? hwndNotTopmost : hwndTopmost);
  });

  @override
  bool get isActivated => !_destroyed && _controller.isActivated;

  @override
  bool get drawsOwnFrame => true;

  @override
  Future<void> keepAbove() async {
    if (!fullScreen.value) _stack(hwndTopmost);
  }

  void _stack(HWND insertAfter) =>
      _position(insertAfter: insertAfter, flags: swpZOrderOnly);

  void _position({
    HWND? insertAfter,
    int width = 0,
    int height = 0,
    required int flags,
  }) {
    final setWindowPos = _setWindowPos ??= _user32SetWindowPos();
    final after = insertAfter ?? HWND.fromAddress(0);
    setWindowPos(_windowHandle(), after, 0, 0, width, height, flags);
  }
}
