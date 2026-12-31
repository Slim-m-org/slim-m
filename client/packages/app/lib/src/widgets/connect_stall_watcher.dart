// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Calls a connect that has run too long what it is to the person waiting: offline.
///
/// The timer belongs to the shell that draws the answer, so it goes when nothing does.
library;

import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../providers/sync_controller.dart';

class ConnectStallWatcher extends ConsumerStatefulWidget {
  const ConnectStallWatcher({required this.child, super.key});

  final Widget child;

  @override
  ConsumerState<ConnectStallWatcher> createState() =>
      _ConnectStallWatcherState();
}

class _ConnectStallWatcherState extends ConsumerState<ConnectStallWatcher> {
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    ref.listenManual(syncControllerProvider, (_, status) {
      if (status != SyncStatus.live) {
        // A retry does not restart the wait: it is the same silence.
        _timer ??= Timer(connectPatience, () => _say(true));
      } else {
        _timer?.cancel();
        _timer = null;
        WidgetsBinding.instance.addPostFrameCallback((_) => _say(false));
      }
    }, fireImmediately: true);
  }

  void _say(bool stalled) {
    if (mounted) ref.read(connectStalledProvider.notifier).state = stalled;
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
