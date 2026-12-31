// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Linux' pop-out in full screen: the video's shape lets go of the window, the
/// state is the window manager's own, and shape and keep-above are taken up
/// again afterwards.
library;

// ignore_for_file: invalid_use_of_internal_member, implementation_imports

import 'dart:ui' show Display, Size;

import 'package:flutter/src/widgets/_window.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/desktop/desktop_window_port.dart' show ResizeEdge;
import 'package:slimm_app/src/desktop/popout/popout_gtk_drag.dart';
import 'package:slimm_app/src/desktop/popout/popout_windowing.dart';
import 'package:slimm_app/src/desktop/popout/popout_windowing_linux.dart';

/// Reports a state only when the test, as the window manager, says so.
class _Controller extends RegularWindowController {
  _Controller(this.log) : super.empty();

  final List<String> log;
  bool _full = false;
  String _title = _windowTitle;

  void become({required bool full}) {
    _full = full;
    notifyListeners();
  }

  @override
  bool get isFullscreen => _full;

  @override
  void setFullscreen(bool fullscreen, {Display? display}) =>
      log.add(fullscreen ? 'ask full' : 'ask window');

  /// GTK reports a changed title before this returns, and says nothing for the same one.
  @override
  void setTitle(String title) {
    log.add('title $title');
    if (title == _title) return;
    _title = title;
    notifyListeners();
  }

  @override
  void destroy() => log.add('destroy');

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Gtk implements GtkWindowDrag {
  _Gtk(this.log, {required this.onWayland});

  final List<String> log;

  @override
  final bool onWayland;

  @override
  Size size = const Size(640, 400);

  bool gone = false;
  bool _fills = true;
  set fillsScreen(bool fills) => _fills = fills;

  @override
  bool get fillsScreen {
    if (gone) fail('asked about a window that is gone');
    return _fills;
  }

  @override
  void fitAspect(double aspect, {required Size min}) =>
      log.add('fit ${aspect.toStringAsFixed(2)}');

  @override
  void limitShape({required Size min, double? aspect}) =>
      log.add('hold ${aspect?.toStringAsFixed(2)}');

  @override
  void freeShape({required Size min}) => log.add('let go');

  @override
  void keepAbove(bool above) => log.add('gtk above $above');

  @override
  void resizeTo(Size size) => log.add('resize ${size.width}x${size.height}');

  @override
  void resize(ResizeEdge edge) {}

  @override
  void dispose() => gone = true;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Kwin implements PopOutKwin {
  _Kwin(this.log);

  final List<String> log;

  @override
  Future<void> addRule(String title) async => log.add('rule $title');

  @override
  Future<void> removeRule() async {}

  @override
  Future<void> keepAbove(String title, {required bool above}) async =>
      log.add('kwin above $above $title');
}

const _windowTitle = popOutWindowTitle;
const _fullTitle = popOutFullScreenTitle;
const _settled = Duration(milliseconds: 300);

({LinuxPopOutWindow window, _Controller wm, _Gtk gtk, List<String> log})
_popOut({bool wayland = true, bool tearDown = true}) {
  final log = <String>[];
  final wm = _Controller(log);
  final gtk = _Gtk(log, onWayland: wayland);
  final window = LinuxPopOutWindow(
    wm,
    gtk,
    title: _windowTitle,
    decorated: false,
    kwin: _Kwin(log),
  );
  if (tearDown) addTearDown(window.destroy);
  return (window: window, wm: wm, gtk: gtk, log: log);
}

/// What has been logged since the last call.
List<String> _take(List<String> log) {
  final out = [...log];
  log.clear();
  return out;
}

void main() {
  testWidgets('the shape lets go before the screen is asked for', (
    tester,
  ) async {
    final rig = _popOut();
    rig.window.fitAspect(16 / 9);
    _take(rig.log);
    rig.window.setFullScreen(true);
    expect(_take(rig.log), ['let go', 'ask full']);
    expect(rig.window.fullScreen.value, isFalse, reason: 'not there yet');
    rig.wm.become(full: true);
    expect(rig.window.fullScreen.value, isTrue);
    await tester.pump(_settled);
    expect(rig.log, isNot(contains('ask full')));
  });

  testWidgets('keep-above ends with full screen and begins again after it', (
    tester,
  ) async {
    final rig = _popOut();
    rig.window.setFullScreen(true);
    _take(rig.log);
    rig.wm.become(full: true);
    expect(_take(rig.log), [
      'title $_fullTitle',
      'let go',
      'gtk above false',
      'kwin above false $_fullTitle',
    ]);
    await rig.window.keepAbove();
    expect(_take(rig.log), isEmpty, reason: 'the late first request');

    rig.window.setFullScreen(false);
    rig.wm.become(full: false);
    expect(_take(rig.log), ['ask window', 'title $_windowTitle']);
    await tester.pump(_settled);
    expect(_take(rig.log), [
      'gtk above true',
      'rule $_windowTitle',
      'kwin above true $_windowTitle',
    ]);
  });

  testWidgets('X11 is asked through GTK, and KWin by its rule alone', (
    tester,
  ) async {
    final rig = _popOut(wayland: false);
    rig.wm.become(full: true);
    rig.wm.become(full: false);
    await tester.pump(_settled);
    expect(rig.log.where((l) => l.startsWith('kwin')), isEmpty);
    expect(rig.log, containsAllInOrder(['gtk above false', 'gtk above true']));
  });

  testWidgets('the window manager can start and end it by itself', (
    tester,
  ) async {
    final rig = _popOut();
    rig.window.fitAspect(16 / 9);
    rig.wm.become(full: true);
    expect(rig.window.fullScreen.value, isTrue);
    await tester.pump(_settled);
    rig.wm.become(full: false);
    expect(rig.window.fullScreen.value, isFalse);
    await tester.pump(_settled);
    expect(rig.log.where((l) => l.startsWith('ask')), isEmpty);
  });

  testWidgets('a full screen cut to the shape is asked for again, once', (
    tester,
  ) async {
    final rig = _popOut();
    rig.window.fitAspect(4 / 3);
    rig.gtk.fillsScreen = false;
    rig.wm.become(full: true);
    _take(rig.log);
    await tester.pump(_settled);
    expect(_take(rig.log), ['ask window']);
    rig.wm.become(full: false);
    rig.wm.become(full: false);
    await tester.pump(popOutSettleAfter);
    expect(_take(rig.log), ['ask full']);
    expect(rig.window.fullScreen.value, isTrue, reason: 'nobody left it');
    rig.wm.become(full: true);
    await tester.pump(_settled);
    await tester.pump(_settled);
    expect(_take(rig.log), isEmpty);
    rig.wm.become(full: false);
    expect(rig.window.fullScreen.value, isFalse);
    await tester.pump(_settled);
  });

  for (final (name, end) in <(String, void Function(LinuxPopOutWindow))>[
    ('is told when the window stays out of it', (_) {}),
    ('can still be left at once', (window) => window.setFullScreen(false)),
  ]) {
    testWidgets('a full screen asked for again $name', (tester) async {
      final rig = _popOut();
      rig.window.fitAspect(4 / 3);
      rig.gtk.fillsScreen = false;
      rig.wm.become(full: true);
      await tester.pump(_settled);
      rig.wm.become(full: false);
      end(rig.window);
      await tester.pump(popOutSettleAfter);
      await tester.pump(popOutSettleAfter);
      expect(rig.window.fullScreen.value, isFalse);
      await tester.pump(_settled);
      expect(rig.log.last, 'kwin above true $_windowTitle');
    });
  }

  testWidgets('left again within the settling time, it stays a window', (
    tester,
  ) async {
    final rig = _popOut();
    rig.window.fitAspect(16 / 9);
    rig.gtk.fillsScreen = false;
    rig.window.setFullScreen(true);
    rig.wm.become(full: true);
    await tester.pump(const Duration(milliseconds: 100));
    rig.window.setFullScreen(false);
    rig.wm.become(full: false);
    _take(rig.log);
    for (var i = 0; i < 4; i++) {
      await tester.pump(_settled);
    }
    expect(rig.log.where((l) => l.startsWith('ask')), isEmpty);
    expect(rig.window.fullScreen.value, isFalse);
  });

  testWidgets('closed within the settling time, it is not asked again', (
    tester,
  ) async {
    final rig = _popOut(tearDown: false);
    rig.window.setFullScreen(true);
    rig.wm.become(full: true);
    await tester.pump(const Duration(milliseconds: 100));
    rig.window.destroy();
    _take(rig.log);
    await tester.pump(_settled);
    expect(rig.log, isEmpty);
  });

  testWidgets('a leave the desktop is slow to answer is not undone', (
    tester,
  ) async {
    final rig = _popOut();
    rig.gtk.fillsScreen = false;
    rig.wm.become(full: true);
    await tester.pump(const Duration(milliseconds: 240));
    _take(rig.log);
    rig.window.setFullScreen(false);
    await tester.pump(const Duration(milliseconds: 40));
    rig.wm.become(full: false);
    await tester.pump(_settled);
    await tester.pump(_settled);
    expect(rig.log.where((l) => l.startsWith('ask')), ['ask window']);
    expect(rig.window.fullScreen.value, isFalse);
  });

  testWidgets('back with the same picture, the size is left alone', (
    tester,
  ) async {
    final rig = _popOut();
    rig.window.fitAspect(16 / 9);
    rig.window.setFullScreen(true);
    rig.wm.become(full: true);
    rig.window.fitAspect(4 / 3);
    rig.window.fitAspect(16 / 9);
    rig.window.setFullScreen(false);
    _take(rig.log);
    rig.wm.become(full: false);
    await tester.pump(_settled);
    expect(rig.log.where((l) => l.startsWith('fit')), isEmpty);
    expect(rig.log, contains('hold 1.78'));
  });

  testWidgets('a picture of another shape is fitted once the window is back', (
    tester,
  ) async {
    final rig = _popOut();
    rig.window.fitAspect(16 / 9);
    rig.window.setFullScreen(true);
    rig.wm.become(full: true);
    _take(rig.log);
    rig.window.fitAspect(4 / 3);
    expect(_take(rig.log), isEmpty);
    rig.wm.become(full: false);
    expect(rig.log, isNot(contains('fit 1.33')), reason: 'still on its way');
    // The size arrives after the state on X11.
    await tester.pump(const Duration(milliseconds: 200));
    rig.wm.become(full: false);
    await tester.pump(const Duration(milliseconds: 200));
    expect(rig.log, isNot(contains('fit 1.33')));
    await tester.pump(_settled);
    expect(rig.log.where((l) => l.startsWith('fit')), ['fit 1.33']);
  });

  testWidgets('a side drag cut short by full screen never resizes it', (
    tester,
  ) async {
    final rig = _popOut();
    rig.window.fitAspect(16 / 9);
    rig.window.beginResize(ResizeEdge.right);
    rig.gtk.size = const Size(900, 400);
    rig.wm.become(full: false);
    rig.wm.become(full: true);
    await tester.pump(_settled);
    expect(rig.log.where((l) => l.startsWith('resize')), isEmpty);
  });

  testWidgets('a side drag still settles in the shape of the video', (
    tester,
  ) async {
    final rig = _popOut();
    rig.window.fitAspect(16 / 9);
    rig.window.beginResize(ResizeEdge.right);
    rig.gtk.size = const Size(960, 400);
    rig.wm.become(full: false);
    await tester.pump(_settled);
    expect(rig.log.last, 'resize 960.0x540.0');
  });

  testWidgets('two windows are each in a state of their own', (tester) async {
    final first = _popOut();
    final second = _popOut();
    first.wm.become(full: true);
    expect(first.window.fullScreen.value, isTrue);
    expect(second.window.fullScreen.value, isFalse);
    await tester.pump(_settled);
  });
}
