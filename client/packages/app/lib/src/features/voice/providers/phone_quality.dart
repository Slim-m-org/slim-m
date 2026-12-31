// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Which microphones are in phone quality, and when to say so during a call.
library;

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_rtc/rtc.dart';

import '../../../providers/session_scope.dart';
import 'voice_controller.dart';

/// Picker ids of the microphones in phone quality now.
///
/// Kept alive: a disposal scheduled as a menu closes would outlive its screen.
final phoneQualityInputsProvider = FutureProvider<Set<String>>((ref) {
  final controller = ref.watch(voiceControllerProvider.notifier);
  final changes = controller.devices.audioDeviceChanges.listen(
    (_) => ref.invalidateSelf(),
  );
  // A headset changes profile when a call opens it.
  void again() => ref.invalidateSelf();
  final mic = controller.health.phoneMic..addListener(again);
  ref.onDispose(() {
    unawaited(changes.cancel());
    mic.removeListener(again);
  });
  return controller.health.phoneQualityInputs();
});

/// The microphone to tell the person about, once per device and call.
final phoneMicNoticeProvider = NotifierProvider<PhoneMicNotice, PhoneMic?>(
  PhoneMicNotice.new,
);

class PhoneMicNotice extends Notifier<PhoneMic?> {
  late Set<String> _said;

  @override
  PhoneMic? build() {
    followSession(ref);
    _said = {};
    final mic = ref.watch(voiceControllerProvider.notifier).health.phoneMic;
    ref.listen(voiceControllerProvider.select((s) => s.channelId), (_, _) {
      _said.clear();
    });
    void follow() => state = _toSay(mic.value, state);
    mic.addListener(follow);
    ref.onDispose(() => mic.removeListener(follow));
    return _toSay(mic.value, null);
  }

  PhoneMic? _toSay(PhoneMic? mic, PhoneMic? saying) {
    if (saying != null && saying.deviceId != mic?.deviceId) {
      _said.add(saying.deviceId);
    }
    if (mic == null || !mic.betterExists || _said.contains(mic.deviceId)) {
      return null;
    }
    return mic;
  }

  void dismiss() {
    if (state case final saying?) _said.add(saying.deviceId);
    state = null;
  }
}
