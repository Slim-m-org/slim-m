// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../browser_back_guard.dart'
    show DrawerBackHandle, drawerBackProvider;

/// System back closes the open drawer of the [Scaffold] above it before the router sees it.
///
/// go_router pops the innermost navigator that can pop, which is the channel page, so a drawer
/// on the shell's own page would otherwise be skipped and the channel left.
class CloseDrawerOnBack extends ConsumerStatefulWidget {
  const CloseDrawerOnBack({required this.child, super.key});

  final Widget child;

  @override
  ConsumerState<CloseDrawerOnBack> createState() => _CloseDrawerOnBackState();
}

class _CloseDrawerOnBackState extends ConsumerState<CloseDrawerOnBack> {
  late final DrawerBackHandle _handle;

  @override
  void initState() {
    super.initState();
    _handle = ProviderScope.containerOf(
      context,
      listen: false,
    ).read(drawerBackProvider);
    _handle.close = _close;
  }

  @override
  void dispose() {
    if (_handle.close == _close) _handle.close = null;
    super.dispose();
  }

  Future<bool> _onBack() async => _close();

  bool _close() {
    if (ModalRoute.of(context)?.isCurrent != true) return false;
    final scaffold = Scaffold.maybeOf(context);
    if (scaffold == null) return false;
    // A window grown wide loses the drawer while the Scaffold still calls it open.
    if (scaffold.hasEndDrawer && scaffold.isEndDrawerOpen) {
      scaffold.closeEndDrawer();
      return true;
    }
    if (scaffold.isDrawerOpen) {
      scaffold.closeDrawer();
      return true;
    }
    return false;
  }

  @override
  Widget build(BuildContext context) {
    if (Router.maybeOf(context) == null) return widget.child;
    return BackButtonListener(
      onBackButtonPressed: _onBack,
      child: widget.child,
    );
  }
}
