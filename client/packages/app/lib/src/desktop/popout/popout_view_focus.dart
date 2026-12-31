// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Moves Flutter's focus into the pop-out that has the keyboard, and back to
/// the main window after it, which the Linux engine does not do by itself.
/// See "Keyboard focus in a pop-out" in docs/window-states.md.
library;

// ignore_for_file: invalid_use_of_internal_member, implementation_imports

import 'dart:async';
import 'dart:ui'
    show AppLifecycleState, ViewFocusDirection, ViewFocusEvent, ViewFocusState;

import 'package:flutter/src/widgets/_window.dart';
import 'package:flutter/widgets.dart';

/// Reports each window's focus to Flutter as the Windows engine reports it.
class PopOutViewFocus with WidgetsBindingObserver {
  final _views = <RegularWindowController, int>{};
  bool _observing = false;
  bool _scheduled = false;

  /// The pop-out's view that was last given the focus; null while the main window has it.
  int? _given;

  void add(RegularWindowController window, {required int viewId}) {
    _views[window] = viewId;
    window.addListener(_soon);
    if (_observing) return;
    _observing = true;
    WidgetsBinding.instance.addObserver(this);
  }

  /// Must come before [window] is destroyed, after which it cannot be asked.
  void remove(RegularWindowController window) {
    window.removeListener(_soon);
    _views.remove(window);
    _soon();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) => _soon();

  /// Waits for the event at hand to end: a switch between two windows comes as
  /// several, in no fixed order, and Flutter parks the focus on one of them.
  void _soon() {
    if (_scheduled) return;
    _scheduled = true;
    Timer.run(() {
      _scheduled = false;
      _follow();
      _restWithoutPopOut();
    });
  }

  /// Listens on after the last pop-out until the main window has the focus back.
  void _restWithoutPopOut() {
    if (!_observing || _views.isNotEmpty || _given != null) return;
    _observing = false;
    WidgetsBinding.instance.removeObserver(this);
  }

  void _follow() {
    final binding = WidgetsBinding.instance;
    for (final MapEntry(key: window, value: viewId) in _views.entries) {
      if (!window.isActivated) continue;
      final parked =
          binding.focusManager.primaryFocus == binding.focusManager.rootScope;
      if (_given != viewId || parked) _give(viewId);
      _given = viewId;
      return;
    }
    final state = binding.lifecycleState;
    // Another app may be in front, and then nothing here has the keyboard.
    final mainActive = state == null || state == AppLifecycleState.resumed;
    if (_given == null || !mainActive) return;
    _given = null;
    final main = binding.platformDispatcher.implicitView;
    if (main != null) _give(main.viewId);
  }

  void _give(int viewId) =>
      WidgetsBinding.instance.platformDispatcher.onViewFocusChange?.call(
        ViewFocusEvent(
          viewId: viewId,
          state: ViewFocusState.focused,
          direction: ViewFocusDirection.undefined,
        ),
      );
}
