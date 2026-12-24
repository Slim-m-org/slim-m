// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The call stage's notice that our own shared screen has no picture for now.
library;

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../../widgets/status_pill.dart';
import '../providers/voice_controller.dart';
import '../providers/voice_flags.dart';
import 'call_notice.dart';

/// Null unless a running share is paused; viewers keep seeing its last picture.
CallNotice? sharePausedNotice(
  WidgetRef ref,
  VoiceFlags voice,
  CloseCallNotice close,
) {
  if (!voice.screenSharing || !voice.sharePaused) return null;
  return (
    id: 'share-paused',
    child: StatusPill(
      severity: BannerSeverity.warning,
      message:
          "Your screen share is paused. The monitor you're sharing isn't "
          'available.',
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
      onDismiss: close('share-paused'),
    ),
  );
}
