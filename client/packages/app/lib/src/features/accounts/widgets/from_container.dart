// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Reads a provider from an account's own container, which is not the one the widget sits under.
library;

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Rebuilds with what [provider] holds in [container], which is not the
/// container this widget sits under.
class FromContainer<T> extends StatefulWidget {
  const FromContainer({
    super.key,
    required this.container,
    required this.provider,
    required this.builder,
  });

  final ProviderContainer container;
  final ProviderListenable<T> provider;
  final Widget Function(BuildContext context, T value) builder;

  @override
  State<FromContainer<T>> createState() => FromContainerState<T>();
}

class FromContainerState<T> extends State<FromContainer<T>> {
  late ProviderSubscription<T> _held;

  @override
  void initState() {
    super.initState();
    _listen();
  }

  @override
  void didUpdateWidget(FromContainer<T> oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.container == widget.container &&
        oldWidget.provider == widget.provider) {
      return;
    }
    _held.close();
    _listen();
  }

  void _listen() =>
      _held = widget.container.listen<T>(widget.provider, (_, _) => _changed());

  /// That container's own scope refreshes it while building, when no widget
  /// outside that scope may be marked; such a change is taken after the frame.
  void _changed() {
    final scheduler = SchedulerBinding.instance;
    // Never BuildOwner.debugBuilding, which is always false outside a debug build.
    if (scheduler.schedulerPhase != SchedulerPhase.persistentCallbacks) {
      return setState(() {});
    }
    scheduler.addPostFrameCallback((_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _held.close();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.builder(context, _held.read());
}
