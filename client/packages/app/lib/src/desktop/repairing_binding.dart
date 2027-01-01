// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The widgets binding of the app, with [RepairsSemanticsUpdates] on the
/// systems whose engine needs it.
library;

import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:slimm_platform/platform.dart' show isMacOSHost, isWindowsHost;

import 'semantics_update_repair.dart';

/// Linux, the phones and the web take an update as it is, each in its own code.
WidgetsBinding ensureAppBinding() {
  if (isMacOSHost || isWindowsHost) _RepairingBinding();
  return WidgetsFlutterBinding.ensureInitialized();
}

class _RepairingBinding extends WidgetsFlutterBinding
    with RepairsSemanticsUpdates {}

/// Sends each view's semantics through a [SemanticsTreeRepair] of its own.
mixin RepairsSemanticsUpdates on RendererBinding {
  final _repairs = Expando<SemanticsTreeRepair>();
  final _asked = <int>{};

  @override
  ui.SemanticsUpdateBuilder createSemanticsUpdateBuilder() =>
      RepairingSemanticsUpdateBuilder(
        create: super.createSemanticsUpdateBuilder,
        repair: _repair,
      );

  void _repair(
    Map<int, SemanticsNodeUpdate> update,
    ui.SemanticsUpdateBuilder to,
  ) {
    final (view, owner) = _sourceOf(update) ?? (null, null);
    if (view == null || owner == null) {
      for (final (:children, :place, :send) in update.values) {
        send(to, children, place.rect, place.transform);
      }
      return;
    }
    final repair = _repairs[owner] ??= SemanticsTreeRepair();
    final plan = repair.plan(
      update,
      isAlive: (id) => owner.getSemanticsNode(id) != null,
    );
    if (plan.detach.isNotEmpty) {
      final first = super.createSemanticsUpdateBuilder();
      plan.detach.forEach((id, kept) => repair.send(id, kept, first));
      view.updateSemantics(first.build());
    }
    plan.nodes.forEach((id, children) => repair.send(id, children, to));
    // A node that came may be asked for again: ids are reused, and it can move again.
    _asked.removeAll(update.keys);
    _askFor({...plan.missing, ...plan.misplaced}, owner);
  }

  /// Only the root's id 0 is shared between views, so any other node names its view.
  (ui.FlutterView, SemanticsOwner)? _sourceOf(
    Map<int, SemanticsNodeUpdate> update,
  ) {
    final onlyRoot = update.keys.every((id) => id == 0);
    for (final view in renderViews) {
      final owner = view.owner?.semanticsOwner;
      if (owner == null) continue;
      final isSource = onlyRoot
          ? !(owner.rootSemanticsNode?.hasChildren ?? true) ||
                update.values.any(
                  (node) => node.children.any(
                    (id) => owner.getSemanticsNode(id) != null,
                  ),
                )
          : update.keys.any(
              (id) => id != 0 && owner.getSemanticsNode(id) != null,
            );
      if (isSource) return (view.flutterView, owner);
    }
    return null;
  }

  /// Has the framework send [ids] with the next frame.
  void _askFor(Set<int> ids, SemanticsOwner owner) {
    final nodes = [
      for (final id in ids)
        if (owner.getSemanticsNode(id) case final node? when _asked.add(id))
          node,
    ];
    if (nodes.isEmpty) return;
    addPostFrameCallback((_) {
      for (final node in nodes) {
        if (!node.attached) continue;
        // Only a changed value marks a node for sending.
        final rect = node.rect;
        node
          ..rect = rect.inflate(1)
          ..rect = rect;
      }
      scheduleFrame();
    });
  }
}
