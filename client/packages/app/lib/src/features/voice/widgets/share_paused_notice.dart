// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Saying that our own shared screen has no picture: the call stage's notice,
/// and the words the share's tile, the call strip and the rail's row use.
library;

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../../widgets/status_banner.dart';
import '../../../widgets/status_pill.dart';
import '../providers/voice_controller.dart';
import '../providers/voice_flags.dart';
import 'call_notice.dart';

const sharePausedLabel = 'Share paused';

const sharePausedMessage =
    "Your screen share is paused. The monitor you're sharing isn't available.";

const shareWindowHiddenMessage =
    'Your window share is paused. Bring the window back to go on.';

const nothingSharedLabel = 'Nothing shared yet';

const nothingSharedMessage =
    'Nothing is being shared yet. Choose a screen or window, or stop sharing.';

const noPictureLabel = 'No picture yet';

const noPictureMessage =
    'The screen gives no picture yet. Wait for it, or stop sharing.';

/// The short and the whole way to say why our share has no picture.
typedef ShareStall = ({String id, String label, String message});

const pausedStall = (
  id: 'share-paused',
  label: sharePausedLabel,
  message: sharePausedMessage,
);

const windowHiddenStall = (
  id: 'share-window-hidden',
  label: sharePausedLabel,
  message: shareWindowHiddenMessage,
);

const nothingSharedStall = (
  id: 'share-nothing-yet',
  label: nothingSharedLabel,
  message: nothingSharedMessage,
);

const noPictureStall = (
  id: 'share-no-picture',
  label: noPictureLabel,
  message: noPictureMessage,
);

/// Null while a share has its picture, or none runs.
ShareStall? shareStallOf(VoiceFlags voice) => voice.showsSharePaused
    ? pausedStall
    : voice.showsShareWindowHidden
    ? windowHiddenStall
    : voice.showsNothingShared
    ? nothingSharedStall
    : voice.showsNoPictureYet
    ? noPictureStall
    : null;

/// Null unless a running share has no picture to send.
CallNotice? sharePausedNotice(
  WidgetRef ref,
  VoiceFlags voice,
  CloseCallNotice close,
) {
  final stall = shareStallOf(voice);
  if (stall == null) return null;
  return (
    id: stall.id,
    child: StatusPill(
      severity: BannerSeverity.warning,
      message: stall.message,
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
      onDismiss: close(stall.id),
    ),
  );
}

/// Said once, calmly, after a share that never showed anything; it closes itself.
CallNotice? nothingWasSharedNotice(WidgetRef ref, VoiceFlags voice) {
  if (!voice.nothingWasShared) return null;
  return (
    id: 'share-came-to-nothing',
    child: StatusBanner(
      message: 'Nothing was shared.',
      onDismiss: ref
          .read(voiceControllerProvider.notifier)
          .share
          .dismissNothingShared,
    ),
  );
}
