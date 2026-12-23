// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// When a removed or swapped-out account's container may be disposed.
library;

import 'dart:async';

import 'package:flutter/scheduler.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

class ContainerRetirement {
  /// Containers that were on screen and whose widgets no frame has unmounted yet.
  final Set<ProviderContainer> _stillMounted = {};

  void markOnScreen(ProviderContainer container) =>
      _stillMounted.add(container);

  /// Closes after the frame that stops showing it, so no widget builds or
  /// reads from a closed container. A hidden window draws no frame, so there a
  /// container with no widgets under it is closed at once instead: waiting
  /// would keep a removed account's socket and timers alive until it is shown.
  ///
  /// Completes once it is closed.
  Future<void> closeWhenUnshown(ProviderContainer container) {
    final closed = Completer<void>();
    void close() {
      container.dispose();
      closed.complete();
    }

    final scheduler = SchedulerBinding.instance;
    if (!scheduler.framesEnabled && !_stillMounted.contains(container)) {
      Timer.run(close);
      return closed.future;
    }
    scheduler.addPostFrameCallback((_) => close());
    scheduler.ensureVisualUpdate();
    return closed.future;
  }

  /// Released by the first frame after the notify that swaps the tree; a
  /// frame drawn while the activation was still awaiting showed it unchanged.
  void releaseAfterSwap(ProviderContainer container) {
    SchedulerBinding.instance.addPostFrameCallback(
      (_) => _stillMounted.remove(container),
    );
  }
}
