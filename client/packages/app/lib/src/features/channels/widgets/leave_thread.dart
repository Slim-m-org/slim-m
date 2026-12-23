// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Leaving a private thread, from its row's menu and from its settings.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:slimm_data/data.dart';

import '../../../providers/providers.dart';
import '../../../routing/routes.dart';
import '../../../widgets/confirm_dialog.dart';
import '../../../widgets/run_guarded.dart';
import '../providers/thread_care.dart';

Future<bool> confirmLeavingThread(BuildContext context, Channel thread) =>
    confirmDangerousAction(
      context,
      title: 'Leave "${thread.name}"?',
      message:
          'You no longer see the thread. To come back, somebody in it has to '
          'add you.',
      confirmLabel: 'Leave thread',
      cancelLabel: 'Stay',
    );

/// Takes the person themselves out of [thread]; the sentence of what failed, or null. Where it
/// was open, [router] goes to the channel it belongs to.
Future<String?> leaveThread(
  ProviderContainer container,
  GoRouter router,
  Channel thread, {
  required bool wasOpen,
}) async {
  final me = container.read(sessionProvider).tokens?.userId;
  if (me == null) return null;
  final failure = await runGuarded(
    whatFailed: 'leave the thread',
    action: () => container.read(threadCareProvider(thread.id)).remove(me),
  );
  if (failure == null && wasOpen) {
    router.go(Routes.channel(thread.privateUnder!));
  }
  return failure;
}
