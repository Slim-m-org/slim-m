// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Asks before a settings draft behind a Save bar is left, so closing never
/// drops an unsaved edit without a word.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../../routing/close_screen.dart';
import '../../../widgets/confirm_dialog.dart';
import 'settings_sub_pages.dart';

/// Whether a draft holds unsaved edits, and the question asked before it is lost.
class DraftLeaveGuard extends ChangeNotifier implements SettingsLeaveGuard {
  DraftLeaveGuard(this._confirm);

  final Future<bool> Function() _confirm;
  bool _dirty = false;
  bool _disposed = false;

  @override
  bool get blocking => _dirty;

  set dirty(bool value) {
    if (_disposed || value == _dirty) return;
    _dirty = value;
    notifyListeners();
  }

  @override
  Future<bool> confirmLeave() => _confirm();

  /// True when nothing is unsaved, or the person chose to discard it.
  Future<bool> allowLeave() async => !_dirty || await _confirm();

  /// Sets [dirty] from [isDirty] once this frame is built, since a build may not notify its ancestors.
  void reportAfterFrame(bool Function() isDirty) {
    if (_disposed || isDirty() == _dirty) return;
    WidgetsBinding.instance.addPostFrameCallback((_) => dirty = isDirty());
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}

/// The question every settings draft asks before its edits are thrown away.
Future<bool> confirmDiscardChanges(BuildContext context, {Key? confirmKey}) =>
    confirmChoice(
      context,
      title: 'Discard your changes?',
      message: 'What you changed since the last save is lost.',
      confirmLabel: 'Discard',
      cancelLabel: 'Keep editing',
      confirmVariant: AppButtonVariant.danger,
      confirmKey: confirmKey,
    );

/// True when the drafts this [context] sits beside let go: the pane's in a
/// settings pane, otherwise every one on its route, asking each that is dirty.
Future<bool> draftsLetGo(BuildContext context) =>
    SettingsSubPages.maybeOf(context)?.canLeave() ?? routeLetsGo(context);

/// Drafts below this are left without asking, as in the first-run setup, where moving on is the point.
class UnguardedDrafts extends InheritedWidget {
  const UnguardedDrafts({super.key, required super.child});

  @override
  bool updateShouldNotify(UnguardedDrafts oldWidget) => false;
}

/// The drafts on one route, where one question covers every unsaved one.
class _RouteDrafts {
  _RouteDrafts._(this._route);

  static final _all = Expando<_RouteDrafts>('route drafts');

  final Route<Object?> _route;
  final _guards = <DraftLeaveGuard>[];
  Future<bool>? _asking;

  static _RouteDrafts join(Route<Object?> route, DraftLeaveGuard guard) {
    final drafts = _all[route] ??= _RouteDrafts._(route);
    if (drafts._guards.isEmpty) addRouteLeaveCheck(route, drafts.letGo);
    drafts._guards.add(guard);
    return drafts;
  }

  void leave(DraftLeaveGuard guard) {
    _guards.remove(guard);
    if (_guards.isEmpty) removeRouteLeaveCheck(_route, letGo);
  }

  bool get asking => _asking != null;

  bool get unsaved => _guards.any((g) => g.blocking);

  Future<bool> letGo() => _asking ??= _ask().whenComplete(() => _asking = null);

  Future<bool> _ask() async {
    final first = _guards.where((g) => g.blocking).firstOrNull;
    return first == null || await first.confirmLeave();
  }

  void discard() {
    for (final guard in _guards) {
      guard.dirty = false;
    }
  }
}

/// Guards a draft behind a Save button: in a settings pane it is one of the
/// pane's guards, anywhere else a back or dismiss asks first while [dirty] and
/// not [saving], since what is on its way to the server is not being discarded.
class DraftLeaveScope extends StatefulWidget {
  const DraftLeaveScope({
    super.key,
    required this.dirty,
    required this.saving,
    required this.child,
  });

  final bool dirty;
  final bool saving;
  final Widget child;

  @override
  State<DraftLeaveScope> createState() => _DraftLeaveScopeState();
}

class _DraftLeaveScopeState extends State<DraftLeaveScope> {
  late final _draft = DraftLeaveGuard(() => confirmDiscardChanges(context));
  late final bool _unguarded =
      context.getInheritedWidgetOfExactType<UnguardedDrafts>() != null;
  late final SettingsSubPageStack? _pane = _unguarded
      ? null
      : SettingsSubPages.maybeOf(context);
  Route<Object?>? _route;
  _RouteDrafts? _drafts;

  @override
  void initState() {
    super.initState();
    _pane?.addPaneGuard(_draft);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_unguarded || _pane != null) return;
    final route = ModalRoute.of(context);
    if (identical(route, _route)) return;
    _drafts?.leave(_draft);
    _route = route;
    _drafts = route == null ? null : _RouteDrafts.join(route, _draft);
  }

  @override
  void dispose() {
    _drafts?.leave(_draft);
    _pane?.removePaneGuard(_draft);
    _draft.dispose();
    super.dispose();
  }

  /// Every [PopScope] on a route hears one refused back, so only the first of them asks and pops.
  Future<void> _popUnlessKept(bool didPop) async {
    final drafts = _drafts!;
    if (didPop || drafts.asking || !drafts.unsaved) return;
    if (!await drafts.letGo() || !mounted) return;
    drafts.discard();
    Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    _draft.reportAfterFrame(() => widget.dirty && !widget.saving);
    if (_unguarded || _pane != null) return widget.child;
    return ListenableBuilder(
      listenable: _draft,
      builder: (context, child) => PopScope(
        canPop: !_draft.blocking,
        onPopInvokedWithResult: (didPop, _) =>
            unawaited(_popUnlessKept(didPop)),
        child: child!,
      ),
      child: widget.child,
    );
  }
}
