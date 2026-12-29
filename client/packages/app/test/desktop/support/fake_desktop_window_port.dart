// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A [DesktopWindowPort] with no window, no plugin channel, and no platform
/// behind it at all - shared across every desktop-shell test that needs one
/// rather than each rebuilding its own copy.
library;

import 'dart:async';

import 'package:slimm_app/src/desktop/desktop_window_port.dart';
import 'package:slimm_app/src/desktop/window_geometry.dart';

class FakeDesktopWindowPort implements DesktopWindowPort {
  final _controller = StreamController<DesktopWindowEventKind>.broadcast();

  bool maximized = false;
  bool fullScreen = false;
  bool visible = true;

  /// Mirrors the real port: a query while false is the call that segfaults the plugin.
  bool queryable = true;
  int nativeQueryCalls = 0;

  @override
  bool hiddenByApp = false;

  @override
  bool suspendedByCompositor = false;

  /// What the window itself answers, whatever events were or were not sent.
  bool minimized = false;
  int isMinimizedCalls = 0;

  /// Holds every isMinimized answer until it completes.
  Future<void>? minimizedGate;

  /// What the plugin throws instead of answering, as a broken channel would.
  Object? minimizedQueryError;

  @override
  Future<bool> isMinimized() async {
    isMinimizedCalls++;
    if (!queryable) throw const WindowNotQueryable();
    await minimizedGate;
    if (minimizedQueryError case final error?) throw error;
    return minimized;
  }

  @override
  bool get windowQueryable => queryable;

  /// Holds every getBounds answer until it completes.
  Future<void>? boundsGate;
  WindowRect bounds = const WindowRect(x: 10, y: 10, width: 1280, height: 720);

  int hideCalls = 0;
  int focusCalls = 0;
  int minimizeCalls = 0;
  int maximizeCalls = 0;
  int unmaximizeCalls = 0;
  int startDraggingCalls = 0;
  int destroyCalls = 0;
  int showCalls = 0;
  int restoreCalls = 0;
  int centerCalls = 0;
  int hideTitleBarCalls = 0;
  Object? hideTitleBarError;
  int showTitleBarCalls = 0;
  final List<ResizeEdge> startResizingCalls = [];

  WindowSize? lastSize;
  WindowRect? lastBounds;
  bool? lastResizable;

  void emit(DesktopWindowEventKind kind) => _controller.add(kind);

  @override
  Stream<DesktopWindowEventKind> get events => _controller.stream;

  @override
  Future<WindowRect> getBounds() async {
    if (!queryable) nativeQueryCalls++;
    await boundsGate;
    return bounds;
  }

  @override
  Future<bool> isMaximized() async {
    if (!queryable) nativeQueryCalls++;
    return maximized;
  }

  @override
  Future<bool> isFullScreen() async {
    if (!queryable) nativeQueryCalls++;
    return fullScreen;
  }

  @override
  Future<void> hide() async {
    hideCalls++;
    hiddenByApp = true;
  }

  @override
  Future<void> minimize() async {
    minimizeCalls++;
    minimized = true;
  }

  @override
  Future<void> maximize() async {
    maximizeCalls++;
    maximized = true;
  }

  @override
  Future<void> unmaximize() async {
    unmaximizeCalls++;
    maximized = false;
  }

  @override
  Future<void> startDragging() async => startDraggingCalls++;
  @override
  Future<void> startResizing(ResizeEdge edge) async =>
      startResizingCalls.add(edge);
  @override
  Future<void> destroy() async => destroyCalls++;

  @override
  bool canRelaunch = true;
  int relaunchCalls = 0;

  @override
  Future<void> relaunch() async => relaunchCalls++;

  @override
  Future<void> ensureInitialized() async {}
  @override
  Future<void> setBounds(WindowRect rect) async {
    lastBounds = rect;
    bounds = rect;
  }

  @override
  Future<void> setSize(WindowSize size) async => lastSize = size;

  WindowSize? lastMinimumSize;
  @override
  Future<void> setMinimumSize(WindowSize size) async => lastMinimumSize = size;
  @override
  Future<void> center() async => centerCalls++;
  @override
  Future<void> setFullScreen(bool value) async {
    fullScreenCalls.add(value);
    fullScreen = value;
  }

  /// Every value [setFullScreen] was asked for, in order.
  final fullScreenCalls = <bool>[];
  WindowRunState? deferredRunState;

  @override
  void deferRunState(WindowRunState state) => deferredRunState = state;

  @override
  Future<void> show() async {
    showCalls++;
    hiddenByApp = false;
    if (deferredRunState == WindowRunState.maximized) await maximize();
    deferredRunState = null;
  }

  @override
  Future<void> focus() async => focusCalls++;
  @override
  Future<bool> isVisible() async => visible;
  @override
  Future<void> restore() async => restoreCalls++;
  @override
  Future<void> setPreventClose(bool value) async {}
  @override
  Future<void> hideTitleBar() async {
    hideTitleBarCalls++;
    if (hideTitleBarError case final error?) throw error;
  }

  @override
  Future<void> showTitleBar() async => showTitleBarCalls++;
  @override
  Future<void> setResizable(bool value) async => lastResizable = value;
  @override
  Future<List<DisplayArea>> allDisplays() async => const [];
}
