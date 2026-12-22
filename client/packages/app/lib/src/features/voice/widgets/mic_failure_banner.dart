// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The call stage's notices about this person's microphone: why it is not working, with the
/// OS page that fixes it where there is one, and which one took over.
library;

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../../widgets/status_banner.dart';
import '../../../widgets/status_pill.dart';
import '../providers/mic_failure_advice.dart';
import '../providers/mic_failure_providers.dart';
import '../providers/voice_controller.dart';
import 'call_notice.dart';

/// What the id of every [micFailureNotice] starts with.
const micFailureNoticeId = 'mic:';

/// Why the microphone does not work, or null while it does.
CallNotice? micFailureNotice(WidgetRef ref, CloseCallNotice close) {
  final reason = ref.watch(micFailureProvider).valueOrNull;
  final advice = reason == null ? null : micAdviceFor(reason);
  if (reason == null || advice == null) return null;
  final id = '$micFailureNoticeId${reason.name}';
  final settings = advice.settings;
  final launcher = ref.read(micSettingsLauncherProvider);
  return (
    id: id,
    child: StatusPill(
      severity: BannerSeverity.error,
      message: advice.message,
      onDismiss: close(id),
      action: settings == null
          ? null
          : StatusAction(
              label: 'Open settings',
              icon: AppIcons.settings,
              onPressed: () =>
                  unawaited(openMicSettings(settings, launcher: launcher)),
            ),
    ),
  );
}

/// Which microphone took over from a silent one; the choice in Settings is untouched.
CallNotice? micSwitchedNotice(WidgetRef ref) {
  final label = ref.watch(micFallbackNoticeProvider).valueOrNull;
  if (label == null) return null;
  return (
    id: 'mic-switched:$label',
    child: StatusBanner(
      icon: AppIcons.mic,
      message: 'Your microphone went silent. Switched to $label.',
      onDismiss: ref
          .read(voiceControllerProvider.notifier)
          .devices
          .dismissMicFallbackNotice,
    ),
  );
}
