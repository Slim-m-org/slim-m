// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Saying that our own shared screen has no picture for now: the call stage's
/// notice, and the words the call strip and the rail's call row share.
library;

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../../widgets/status_pill.dart';
import '../providers/voice_controller.dart';
import '../providers/voice_flags.dart';
import 'call_notice.dart';

const sharePausedLabel = 'Share paused';

const sharePausedMessage =
    "Your screen share is paused. The monitor you're sharing isn't available.";

const nothingSharedMessage =
    'Nothing is being shared yet. Choose a screen or window, or stop sharing.';

/// Null unless a running share has no picture to send.
CallNotice? sharePausedNotice(
  WidgetRef ref,
  VoiceFlags voice,
  CloseCallNotice close,
) {
  final (id, message) = voice.showsSharePaused
      ? ('share-paused', sharePausedMessage)
      : voice.showsNothingShared
      ? ('share-nothing-yet', nothingSharedMessage)
      : (null, null);
  if (id == null || message == null) return null;
  return (
    id: id,
    child: StatusPill(
      severity: BannerSeverity.warning,
      message: message,
      action: StatusAction(
        label: 'Stop sharing',
        icon: AppIcons.screenShareStop,
        onPressed: () => unawaited(
          ref
              .read(voiceControllerProvider.notifier)
              .share
              .setScreenShare(false),
        ),
      ),
      onDismiss: close(id),
    ),
  );
}
