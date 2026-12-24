// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Saying that our own shared screen has no picture for now: the call stage's
/// notice, and the words the call strip and the rail's call row share.
library;

import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../../widgets/status_pill.dart';
import '../providers/voice_controller.dart';
import '../providers/voice_flags.dart';
import 'call_notice.dart';
import 'call_stage_header.dart' show kCallNoticeBesideFrom;

const sharePausedLabel = 'Share paused';

const sharePausedMessage =
    "Your screen share is paused. The monitor you're sharing isn't available.";

/// Null unless a running share is paused; viewers keep seeing its last picture.
CallNotice? sharePausedNotice(
  WidgetRef ref,
  VoiceFlags voice,
  CloseCallNotice close,
) {
  if (!voice.showsSharePaused) return null;
  return (
    id: 'share-paused',
    child: StatusPill(
      severity: BannerSeverity.warning,
      message: sharePausedMessage,
      action: _StopSharing(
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

/// An icon where the notice has the header to itself, so the sentence is not cut.
class _StopSharing extends StatelessWidget {
  const _StopSharing({required this.onPressed});

  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    const label = 'Stop sharing';
    return MediaQuery.sizeOf(context).width < kCallNoticeBesideFrom
        ? AppIconButton(
            icon: AppIcons.screenShareStop,
            semanticLabel: label,
            tooltip: label,
            size: AppIconButtonSize.sm,
            onPressed: onPressed,
          )
        : AppButton(
            label: label,
            variant: AppButtonVariant.secondary,
            size: AppButtonSize.sm,
            onPressed: onPressed,
          );
  }
}
