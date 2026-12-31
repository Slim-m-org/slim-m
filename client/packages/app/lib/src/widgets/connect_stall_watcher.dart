// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Calls a connect that has run too long what it is to the person waiting: offline.
///
/// The timer belongs to the shell that draws the answer, so it goes when nothing does.
library;

import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../providers/app_lifecycle.dart';
import '../providers/session_scope.dart';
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
    ref.listenManual(
      syncControllerProvider,
      (_, _) => _follow(),
      fireImmediately: true,
    );
    // The next session's silence is its own; the last one's wait does not count.
    ref.listenManual(sessionEpochProvider, (_, _) => _restart());
    // Time asleep is nobody waiting, and the timer would fire the moment the phone wakes.
    ref.listenManual(phonePutAwayProvider, (_, _) => _restart());
  }

  void _restart() {
    _timer?.cancel();
    _timer = null;
    _follow();
  }

  void _follow() {
    if (ref.read(syncControllerProvider) == SyncStatus.live) {
      _timer?.cancel();
      _timer = null;
      WidgetsBinding.instance.addPostFrameCallback((_) => _say(false));
    } else if (!ref.read(phonePutAwayProvider)) {
      // A retry does not restart the wait: it is the same silence.
      _timer ??= Timer(connectPatience, () => _say(true));
    }
  }

  void _say(bool stalled) {
    if (!mounted) return;
    final live = ref.read(syncControllerProvider) == SyncStatus.live;
    if (stalled == live) return;
    ref.read(connectStalledProvider.notifier).state = stalled;
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
