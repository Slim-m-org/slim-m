// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Measures what each noise suppression level costs on this machine, by running
/// each one on the microphone preview for a few seconds and reading the app's own CPU time.
library;

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' show AppLog, LogTag;
import 'package:slimm_platform/platform.dart' show isLinuxHost;
import 'package:slimm_rtc/rtc.dart' show MicPreviewStatus;

import 'process_cpu_time_stub.dart'
    if (dart.library.io) 'process_cpu_time_io.dart'
    as proc;

import 'low_delay.dart';
import 'mic_preview.dart';
import 'noise_suppression.dart';
import 'voice_controller.dart';

/// How long each level settles, then how long it is read for.
const noiseCostWarmUp = Duration(seconds: 1);
const noiseCostWindow = Duration(seconds: 4);

/// The CPU time this process has used so far, or null where this host cannot say.
typedef ProcessCpuReader = Duration? Function();

/// One tick of `/proc/<pid>/stat`'s CPU counters, on every Linux this app runs on.
const _procTick = Duration(milliseconds: 10);

/// The user and system time in a `/proc/<pid>/stat` line, whose name field may itself hold spaces and brackets.
Duration? parseProcStatCpu(String stat) {
  final fields = stat.substring(stat.lastIndexOf(')') + 1).trim().split(' ');
  // After the name the fields restart at the state (field 3), so utime and stime (fields 14, 15) are 11 and 12 in.
  if (fields.length < 13) return null;
  final user = int.tryParse(fields[11]);
  final system = int.tryParse(fields[12]);
  if (user == null || system == null) return null;
  return _procTick * (user + system);
}

Duration? readProcessCpuTime() {
  if (!isLinuxHost) return null;
  final line = proc.readProcStatLine();
  return line == null ? null : parseProcStatCpu(line);
}

final processCpuReaderProvider = Provider<ProcessCpuReader>(
  (ref) => readProcessCpuTime,
);

/// Whether this host can measure at all; low delay sets every level but Standard aside.
final noiseCostAvailableProvider = Provider<bool>(
  (ref) =>
      !ref.watch(lowDelayProvider) &&
      ref.watch(processCpuReaderProvider)() != null,
);

final noiseCostWindowProvider = Provider<({Duration warmUp, Duration window})>(
  (ref) => (warmUp: noiseCostWarmUp, window: noiseCostWindow),
);

/// The measured CPU of each level, as a share of one core.
class NoiseCost {
  const NoiseCost({
    this.measuring,
    this.shares = const {},
    this.failed = false,
  });

  /// The level being read right now; null when idle.
  final NoiseSuppressionChoice? measuring;
  final Map<NoiseSuppressionChoice, double> shares;
  final bool failed;
}

/// The levels worth comparing: what each one adds shows up against Standard.
List<NoiseSuppressionChoice> noiseCostLevels({required bool strongest}) => [
  NoiseSuppressionChoice.standard,
  NoiseSuppressionChoice.strong,
  if (strongest) NoiseSuppressionChoice.strongest,
];

class NoiseCostController extends Notifier<NoiseCost> {
  bool _disposed = false;

  @override
  NoiseCost build() {
    ref.onDispose(() => _disposed = true);
    return const NoiseCost();
  }

  /// Only ever called by a press: it changes the live microphone chain for a few seconds.
  Future<void> measure() async {
    if (state.measuring != null) return;
    final read = ref.read(processCpuReaderProvider);
    final timing = ref.read(noiseCostWindowProvider);
    final input = ref.read(voiceControllerProvider.notifier).input;
    final saved = ref.read(noiseSuppressionProvider);
    final levels = noiseCostLevels(
      strongest: ref.read(strongestSupportedProvider),
    );
    final shares = <NoiseSuppressionChoice, double>{};
    try {
      for (final level in levels) {
        state = NoiseCost(measuring: level, shares: shares);
        input.setNoiseSuppression(level);
        await Future<void>.delayed(timing.warmUp);
        final before = read();
        await Future<void>.delayed(timing.window);
        final after = read();
        if (_disposed) return;
        if (_interrupted(saved)) {
          state = const NoiseCost();
          return;
        }
        if (before == null || after == null) throw StateError('no CPU reading');
        shares[level] =
            (after - before).inMicroseconds / timing.window.inMicroseconds;
      }
      state = NoiseCost(shares: shares);
    } on Object catch (error, stack) {
      AppLog.swallowed(
        LogTag.voice,
        'Noise cost measurement failed',
        error,
        stack,
      );
      if (!_disposed) state = const NoiseCost(failed: true);
    } finally {
      input.setNoiseSuppression(
        _disposed ? saved : ref.read(noiseSuppressionProvider),
      );
    }
  }

  /// A new choice made meanwhile, or a call taking the microphone, ends the run.
  bool _interrupted(NoiseSuppressionChoice saved) =>
      ref.read(noiseSuppressionProvider) != saved ||
      !ref.read(noiseCostReadyProvider);
}

final noiseCostProvider = NotifierProvider<NoiseCostController, NoiseCost>(
  NoiseCostController.new,
);

/// Whether a measurement can run now: nothing else owns the microphone and the preview is capturing.
final noiseCostReadyProvider = Provider<bool>((ref) {
  if (!ref.watch(noiseCostAvailableProvider)) return false;
  if (ref.watch(micPreviewBlockedProvider)) return false;
  return ref.watch(micPreviewProvider).status == MicPreviewStatus.live;
});
