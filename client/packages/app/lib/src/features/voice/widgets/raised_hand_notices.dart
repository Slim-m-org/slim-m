// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What a call says about raised hands: somebody raised one, one's own is about to go down, or a press did nothing.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../../widgets/status_pill.dart';
import '../providers/call_arrivals.dart';
import '../providers/hand_news.dart';
import '../providers/own_hand.dart';
import 'call_notice.dart';

const handRaisedVerb = 'raised a hand';

/// About this device's own hand; null while there is nothing its owner has to know.
CallNotice? ownHandNotice(WidgetRef ref) {
  final hand = ref.watch(ownHandProvider);
  final controller = ref.read(ownHandProvider.notifier);
  if (hand.failure case final message?) {
    return (
      id: 'hand-failure:$message',
      child: StatusPill(
        severity: BannerSeverity.error,
        message: message,
        onDismiss: controller.dismissFailure,
      ),
    );
  }
  if (!hand.lowering) return null;
  return (
    id: 'hand-lowering',
    child: StatusPill(
      icon: AppIcons.raiseHand,
      message: 'Lowering your hand.',
      action: StatusAction(
        label: 'Keep it up',
        icon: AppIcons.raiseHand,
        onPressed: controller.keepUp,
      ),
    ),
  );
}

/// Whose hand just went up; it clears itself after a few seconds.
CallNotice? handNewsNotice(WidgetRef ref) {
  final people = ref.watch(handNewsProvider.select((news) => news.people));
  if (people.isEmpty) return null;
  return (
    id: 'hand-news',
    child: StatusPill(
      icon: AppIcons.raiseHand,
      message: '${callArrivalLine(people, handRaisedVerb)}.',
    ),
  );
}

/// Reads a hand going up to a screen reader wherever in the app its owner is, and keeps this
/// device's own hand looked after while no call is on screen.
void listenToRaisedHands(BuildContext context, WidgetRef ref) {
  ref.listen(ownHandProvider, (before, now) {
    if (now.lowering && !(before?.lowering ?? false)) {
      _say(context, 'Lowering your hand');
    }
  });
  ref.listen(handNewsProvider, (before, now) {
    if (now.serial == (before?.serial ?? 0)) return;
    _say(context, callArrivalLine(now.people, handRaisedVerb));
  });
}

void _say(BuildContext context, String line) {
  final view = View.maybeOf(context);
  if (view == null) return;
  unawaited(
    SemanticsService.sendAnnouncement(
      view,
      line,
      Directionality.maybeOf(context) ?? TextDirection.ltr,
    ),
  );
}
