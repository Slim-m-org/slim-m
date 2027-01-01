// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Opening a thread from outside its channel: the channel list and the threads sheet.
library;

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../routing/breakpoints.dart';
import '../../../routing/routes.dart';
import '../../messages/providers/message_jump.dart';
import '../providers/threads.dart';
import 'channel_rail.dart' show routedChannelId;

/// Shows [threadId] with its channel behind it: beside it where a pane fits,
/// else as a page over it. [messageId] is brought into view when given.
///
/// Takes a [ProviderContainer] because the row or sheet that asks is often gone by then.
void openThreadOverChannel(
  ProviderContainer container,
  GoRouter router,
  double width, {
  required String parentChannelId,
  required String threadId,
  String? messageId,
}) {
  if (routedChannelId(router) != parentChannelId) {
    router.go(Routes.channel(parentChannelId));
  }
  if (LayoutClass.fromWidth(width).fitsThreadPane(width)) {
    dockThread(container, threadId, besideChannelId: parentChannelId);
  } else {
    unawaited(router.push<void>(Routes.thread(threadId)));
  }
  if (messageId != null) {
    unawaited(
      container.read(messageJumpProvider.notifier).jumpTo(threadId, messageId),
    );
  }
}
