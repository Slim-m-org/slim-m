// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_design_system/design_system.dart';

import '../providers/dm_call_ring_controller.dart';
import '../providers/ring_cover.dart';

/// Swallows system back while the full-screen ring covers the app, so it cannot pop the page hidden under it.
///
/// It must sit above the router: observers are asked in registration order and the router's own
/// registers when it mounts. Back is swallowed, not declined, so a reflex press does not hang up on the caller.
class IncomingCallBackGuard extends ConsumerStatefulWidget {
  const IncomingCallBackGuard({required this.child, super.key});

  final Widget child;

  @override
  ConsumerState<IncomingCallBackGuard> createState() =>
      _IncomingCallBackGuardState();
}

class _IncomingCallBackGuardState extends ConsumerState<IncomingCallBackGuard>
    with WidgetsBindingObserver {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  /// What the router last said about handling back, handed on again when the ring goes.
  bool _routerHandlesBack = false;
  bool _announced = false;
  bool _wasCovering = false;

  bool _covering() =>
      ref.read(dmCallRingControllerProvider).visibleIncoming != null &&
      MediaQuery.sizeOf(context).width < kCompactWidth;

  @override
  Future<bool> didPopRoute() async => _covering();

  /// Android only hands back to Flutter while it is told Flutter handles it, which a root page never says.
  bool _onNavigation(NavigationNotification notification) {
    _routerHandlesBack = notification.canHandlePop;
    if (!_covering()) {
      _announced = notification.canHandlePop;
      return false;
    }
    _announce();
    return true;
  }

  void _announce() {
    final handles = _covering() || _routerHandlesBack;
    if (handles == _announced) return;
    _announced = handles;
    NavigationNotification(canHandlePop: handles).dispatch(context);
  }

  @override
  Widget build(BuildContext context) {
    ref.watch(
      dmCallRingControllerProvider.select((s) => s.visibleIncoming != null),
    );
    final covering = _covering();
    ref.read(ringCoverProvider).covering = covering;
    if (covering != _wasCovering) {
      _wasCovering = covering;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _announce();
      });
    }
    return NotificationListener<NavigationNotification>(
      onNotification: _onNavigation,
      child: widget.child,
    );
  }
}
