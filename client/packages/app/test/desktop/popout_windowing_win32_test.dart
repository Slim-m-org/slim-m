// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Windows' pop-out: which hosts are offered one, that it is kept above every
/// other window through SetWindowPos, how it follows a feed's shape, and that a
/// close the main window hears on Windows acts as window_manager's would.
library;

// ignore_for_file: invalid_use_of_internal_member, implementation_imports

import 'dart:ffi' as ffi;
import 'dart:ui' show Display;

import 'package:flutter/services.dart';
import 'package:flutter/src/widgets/_window.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/desktop/desktop_window_port.dart';
import 'package:slimm_app/src/desktop/popout/popout_windowing_native.dart';
import 'package:slimm_app/src/desktop/popout/popout_windowing_win32.dart';

class _FakeController extends RegularWindowController {
  _FakeController() : super.empty();

  Size size = const Size(640, 400);
  bool destroyed = false;
  bool full = false;

  /// Full screen requests, and sizes in physical pixels, in the order they came.
  final log = <Object>[];

  Iterable<Size> get sizes => log.whereType<Size>();

  @override
  Size get contentSize => full ? const Size(1920, 1080) : size;

  @override
  bool get isFullscreen => full;

  /// Dart code the engine runs while it waits for a frame of the new size.
  VoidCallback? whileSizing;

  @override
  bool get isActivated => destroyed ? throw StateError('destroyed') : true;

  @override
  void setFullscreen(bool fullscreen, {Display? display}) {
    log.add(fullscreen);
    whileSizing?.call();
    if (destroyed) fail('destroyed inside its own call');
    full = fullscreen;
  }

  @override
  void destroy() => destroyed = true;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

typedef _Call = ({int window, int insertAfter, int flags});

({
  Win32PopOutWindow window,
  _FakeController controller,
  List<_Call> calls,
  List<VoidCallback> deferred,
})
_popOut({int dpi = 96}) {
  final controller = _FakeController();
  final deferred = <VoidCallback>[];
  final calls = <_Call>[];
  final window = Win32PopOutWindow(
    controller,
    windowHandle: () => ffi.Pointer<ffi.Void>.fromAddress(0x1234),
    defer: deferred.add,
    dpiForWindow: (_) => dpi,
    setWindowPos: (window, insertAfter, x, y, width, height, flags) {
      if (flags == swpSizeOnly) {
        final size = Size(width.toDouble(), height.toDouble());
        controller.log.add(size);
        controller.size = size * (96 / dpi);
        return 1;
      }
      calls.add((
        window: window.address,
        insertAfter: insertAfter.address,
        flags: flags,
      ));
      return 1;
    },
  );
  return (
    window: window,
    controller: controller,
    calls: calls,
    deferred: deferred,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('which hosts offer a pop-out', () {
    test('Windows with the windowing flag gets the Win32 window', () {
      final factory = nativePopOutWindowFactory(
        windowing: true,
        linux: false,
        windows: true,
      );
      expect(factory, same(openWin32PopOutWindow));
    });

    test('Linux keeps its own window', () {
      final factory = nativePopOutWindowFactory(
        windowing: true,
        linux: true,
        windows: false,
      );
      expect(factory, isNotNull);
      expect(factory, isNot(same(openWin32PopOutWindow)));
    });

    test('no flag, or another desktop, gets none', () {
      expect(
        nativePopOutWindowFactory(
          windowing: false,
          linux: false,
          windows: true,
        ),
        isNull,
      );
      expect(
        nativePopOutWindowFactory(
          windowing: true,
          linux: false,
          windows: false,
        ),
        isNull,
      );
    });
  });

  test(
    'keepAbove makes the window topmost without moving or focusing it',
    () async {
      final rig = _popOut();
      await rig.window.keepAbove();
      expect(rig.calls, [(window: 0x1234, insertAfter: -1, flags: 0x13)]);
    },
  );

  test('the window has no OS title bar, so the app draws the frame', () {
    expect(_popOut().window.drawsOwnFrame, isTrue);
  });

  test('once the window exists, it is asked to measure its frame again', () {
    final rig = _popOut();
    rig.window.claimFrame();
    expect(rig.calls, isEmpty);
    rig.deferred.single();
    expect(rig.calls, [
      (window: 0x1234, insertAfter: 0, flags: swpFrameChanged),
    ]);
  });

  test('dragging the video or an edge starts the OS move or resize', () {
    final commands = <(int, int)>[];
    final window = Win32PopOutWindow(
      _FakeController(),
      windowHandle: () => ffi.Pointer<ffi.Void>.fromAddress(0x1234),
      sysCommand: (window, command) => commands.add((window.address, command)),
    );
    window.beginMove();
    window.beginResize(ResizeEdge.bottomRight);
    window.beginResize(ResizeEdge.left);
    expect(commands, [(0x1234, 0xF012), (0x1234, 0xF008), (0x1234, 0xF001)]);
  });

  test('destroy closes the native window, which then has no keyboard', () {
    final rig = _popOut();
    expect(rig.window.isActivated, isTrue);
    rig.window.destroy();
    expect(rig.controller.destroyed, isTrue);
    expect(rig.window.isActivated, isFalse);
  });

  void runDeferred(List<VoidCallback> deferred) {
    for (final run in [...deferred]) {
      run();
    }
    deferred.clear();
  }

  group('full screen', () {
    test('is asked for between frames, and told once the window has it', () {
      final rig = _popOut();
      rig.window.setFullScreen(true);
      expect(rig.controller.log, isEmpty);
      expect(rig.window.fullScreen.value, isFalse);
      runDeferred(rig.deferred);
      expect(rig.controller.log, [true]);
      expect(rig.window.fullScreen.value, isTrue);
      rig.window.setFullScreen(false);
      runDeferred(rig.deferred);
      expect(rig.controller.log, [true, false]);
      expect(rig.window.fullScreen.value, isFalse);
    });

    test('lets other windows in front, and is on top again after it', () async {
      final rig = _popOut();
      rig.window.setFullScreen(true);
      runDeferred(rig.deferred);
      await rig.window.keepAbove();
      expect(rig.calls, [(window: 0x1234, insertAfter: -2, flags: 0x13)]);
      rig.window.setFullScreen(false);
      runDeferred(rig.deferred);
      expect(rig.calls.last, (window: 0x1234, insertAfter: -1, flags: 0x13));
    });

    test('is not resized to a new shape, and goes back in that shape', () {
      final rig = _popOut();
      rig.window.fitAspect(16 / 9);
      rig.window.setFullScreen(true);
      runDeferred(rig.deferred);
      rig.controller.log.clear();
      rig.window.fitAspect(4 / 3);
      runDeferred(rig.deferred);
      expect(rig.controller.log, isEmpty);
      rig.window.setFullScreen(false);
      runDeferred(rig.deferred);
      expect(rig.controller.log, [false, const Size(640, 480)]);
    });

    test('closed while the engine sizes it, it goes once that is over', () {
      final rig = _popOut();
      rig.controller.whileSizing = rig.window.destroy;
      rig.window.setFullScreen(true);
      runDeferred(rig.deferred);
      expect(rig.controller.destroyed, isTrue);
      expect(rig.calls, isEmpty);
    });

    test('a shape that came and went leaves the size as it was', () {
      final rig = _popOut();
      rig.window.fitAspect(16 / 9);
      rig.window.setFullScreen(true);
      rig.window.fitAspect(4 / 3);
      rig.window.fitAspect(16 / 9);
      rig.window.setFullScreen(false);
      runDeferred(rig.deferred);
      expect(rig.controller.log, [const Size(640, 360), true, false]);
    });

    test('a window closed before it is asked is left alone', () {
      final rig = _popOut();
      rig.window.setFullScreen(true);
      rig.window.destroy();
      runDeferred(rig.deferred);
      expect(rig.controller.log, isEmpty);
    });
  });

  group('fitAspect', () {
    test('resizes only once the reporting frame is over', () {
      final rig = _popOut();
      rig.window.fitAspect(16 / 9);
      expect(rig.controller.sizes, isEmpty);
      runDeferred(rig.deferred);
      expect(rig.controller.sizes, [const Size(640, 360)]);
    });

    test('counts in the scale of the screen the window is on', () {
      final rig = _popOut(dpi: 144);
      rig.window.fitAspect(4 / 3);
      runDeferred(rig.deferred);
      expect(rig.controller.sizes, [const Size(960, 720)]);
    });

    test('leaves a user resize alone while the shape holds', () {
      final rig = _popOut();
      rig.window.fitAspect(16 / 9);
      runDeferred(rig.deferred);
      rig.controller.size = const Size(900, 300);
      rig.window.fitAspect(16 / 9 + 0.001);
      runDeferred(rig.deferred);
      expect(rig.controller.sizes, hasLength(1));
    });

    test('never goes below the minimum height', () {
      final rig = _popOut();
      rig.window.fitAspect(32);
      runDeferred(rig.deferred);
      expect(rig.controller.sizes, [const Size(640, 160)]);
    });

    test('ignores a shape with no area', () {
      final rig = _popOut();
      rig.window.fitAspect(0);
      rig.window.fitAspect(double.nan);
      expect(rig.deferred, isEmpty);
    });

    test('a window closed before the resize is left alone', () {
      final rig = _popOut();
      rig.window.fitAspect(16 / 9);
      rig.window.destroy();
      runDeferred(rig.deferred);
      expect(rig.controller.sizes, isEmpty);
    });
  });

  group('a close the main window hears', () {
    late List<String> calls;

    setUp(() {
      calls = [];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(const MethodChannel('window_manager'), (
            call,
          ) async {
            calls.add(call.method);
            return true;
          });
    });

    test('is routed to the app once it holds close', () async {
      final port = WindowManagerDesktopWindowPort();
      final seen = <DesktopWindowEventKind>[];
      final sub = port.events.listen(seen.add);
      addTearDown(sub.cancel);

      await port.setPreventClose(true);
      port.onNativeCloseRequested();
      await pumpEventQueue();
      expect(seen, [DesktopWindowEventKind.close]);
      expect(calls, isNot(contains('destroy')));
    });

    test('quits before the app holds close', () async {
      final port = WindowManagerDesktopWindowPort();
      final seen = <DesktopWindowEventKind>[];
      final sub = port.events.listen(seen.add);
      addTearDown(sub.cancel);

      port.onNativeCloseRequested();
      await pumpEventQueue();
      expect(seen, isEmpty);
      expect(calls, contains('destroy'));
    });
  });
}
