// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The call stage's notices about encryption, each only where somebody can do something about it.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../../widgets/status_pill.dart';
import '../providers/call_privacy.dart';
import '../providers/voice_controller.dart';
import 'call_notice.dart';
import 'call_people_names.dart';
import 'call_privacy_details.dart';

/// How the id of [callListWarningNotice] begins.
const callListWarningId = 'list-warning:';

/// The one serious warning: somebody may be listening whom others do not see.
CallNotice? callListWarningNotice(
  WidgetRef ref,
  String channelId,
  CloseCallNotice close,
) {
  final others = ref.watch(
    channelCallPrivacyProvider(channelId).select((p) => _Ids(p.seeOthers)),
  );
  if (others.isEmpty) return null;
  final id = '$callListWarningId${others.key}';
  return (
    id: id,
    child: Builder(
      builder: (context) => StatusPill(
        severity: BannerSeverity.error,
        icon: AppIcons.warning,
        message: '$callListWarningTitle.',
        action: StatusAction(
          label: 'What to do',
          icon: AppIcons.info,
          onPressed: () =>
              unawaited(showCallPrivacyDetails(context, channelId: channelId)),
        ),
        onDismiss: close(id),
      ),
    ),
  );
}

/// Nobody can be heard: on the way, or after a second try with a button to try again.
CallNotice? callNobodyHeardNotice(
  WidgetRef ref,
  String channelId,
  CloseCallNotice close,
) {
  final (isWaiting, isDeaf) = ref.watch(
    channelCallPrivacyProvider(
      channelId,
    ).select((p) => (p.isWaiting, p.isDeaf)),
  );
  if (isDeaf) {
    return (
      id: 'nobody-heard',
      child: StatusPill(
        severity: BannerSeverity.warning,
        message: "You can't hear anybody here.",
        action: StatusAction(
          label: 'Join again',
          icon: AppIcons.retry,
          onPressed: () => unawaited(
            ref.read(voiceControllerProvider.notifier).join(channelId),
          ),
        ),
        onDismiss: close('nobody-heard'),
      ),
    );
  }
  if (!isWaiting) return null;
  return (
    id: 'waiting-for-others',
    child: StatusPill(
      message: "You can't hear the others yet. This can take a moment.",
      onDismiss: close('waiting-for-others'),
    ),
  );
}

/// Somebody here cannot be heard, or somebody could not come in; both are for them to fix.
CallNotice? callLeftOutNotice(
  WidgetRef ref,
  String channelId,
  CloseCallNotice close,
) {
  final (unheard, turnedAway) = ref.watch(
    channelCallPrivacyProvider(
      channelId,
    ).select((p) => (_Ids(p.unheard), _Ids(p.turnedAway))),
  );
  if (!unheard.isEmpty) {
    final id = 'unheard:${unheard.key}';
    final who = namesInSentence(watchCallNames(ref, unheard.all), brief: true);
    return (
      id: id,
      child: StatusPill(
        severity: BannerSeverity.warning,
        message: "You can't hear $who. Ask them to update or rejoin.",
        onDismiss: close(id),
      ),
    );
  }
  if (turnedAway.isEmpty) return null;
  final id = 'turned-away:${turnedAway.key}';
  final who = namesInSentence(watchCallNames(ref, turnedAway.all), brief: true);
  return (
    id: id,
    child: StatusPill(
      message: "$who couldn't join. Ask them to update the slim-m app.",
      onDismiss: close(id),
    ),
  );
}

/// Member ids that are equal when they hold the same members.
class _Ids {
  const _Ids(this.all);

  final Set<String> all;

  bool get isEmpty => all.isEmpty;

  /// The same for the same members, so a closed notice stays closed until somebody else is in it.
  String get key => (all.toList()..sort()).join(',');

  @override
  bool operator ==(Object other) => other is _Ids && other.key == key;

  @override
  int get hashCode => key.hashCode;
}
