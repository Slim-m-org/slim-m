// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A voice session's microphone noise gate, level meter and the suppression
/// that feeds them.
library;

import 'dart:async';

import 'package:slimm_api/api.dart' show LogLevel;

import 'audio_device_switching.dart';
import 'input_gate.dart';
import 'mic_port.dart';
import 'noise_floor_estimator.dart';
import 'strong_noise_suppression.dart';

/// Smaller moves are not worth a native call or a slider repaint.
const double _kAutoThresholdStepDb = 0.5;

/// What [VoiceInputGate] needs from the session that owns it.
class VoiceInputGateHost {
  const VoiceInputGateHost({
    required this.refresh,
    required this.diag,
    required this.reopenCapture,
    this.mayConfigure = _always,
    this.studioChanged = _ignore,
  });

  final void Function() refresh;
  final void Function(String line, {LogLevel level}) diag;
  final Future<void> Function(String reason) reopenCapture;

  /// False while another account's call owns the process-wide native gate.
  final bool Function() mayConfigure;

  /// Hears each change of Studio, which the encoder follows.
  final void Function(bool on) studioChanged;
}

bool _always() => true;
void _ignore(bool _) {}

/// Owns the gate's settings and pushes them to the native [InputGateMonitor].
class VoiceInputGate {
  VoiceInputGate(
    this._host, {
    required this.gate,
    required this.mic,
    required this.switching,
  }) {
    strong = StrongNoiseSuppression(
      supported: gate.supported,
      supportsStrongest: gate.supported && supportsStrongestNoiseSuppression,
      onChanged: () => unawaited(apply()),
      onNotRunning: () => unawaited(_fallBack()),
      log: _host.diag,
      webrtcNoiseSuppression: () =>
          switching.effectiveProcessing.noiseSuppression,
    );
    gate.onGaveUp = () => unawaited(_fallBack());
    _captureReadings = gate.readings.listen(
      (r) => strong.onReading(
        strongActive: r.strongActive,
        strongestActive: r.strongestActive,
        heard: r.levelDb > kInputFloorDb || !r.measured,
        micOpen: mic.open && !_studio,
        step: r.step,
      ),
    );
  }

  final VoiceInputGateHost _host;
  final InputGateMonitor gate;
  final MicPort mic;
  final AudioDeviceSwitching switching;
  late final StrongNoiseSuppression strong;
  late final StreamSubscription<InputGateReading> _captureReadings;
  bool _gateEnabled = true;
  double _gateThresholdDb = kDefaultInputThresholdDb;
  bool _evenOutLoudSounds = true;
  bool _levelDisplayed = false;
  bool _studio = false;
  NoiseFloorEstimator? _autoThreshold;
  StreamSubscription<InputGateReading>? _autoReadings;
  final _autoThresholds = StreamController<double>.broadcast();

  bool get supported => gate.supported;

  /// Whether quiet frames are being silenced.
  bool get gateOn => gate.supported && _gateEnabled && !_studio;

  /// Which noise filter really runs on the microphone.
  String get noiseFilter {
    if (_studio) return 'studio';
    if (gate.supported && !strong.fellBack) {
      if (strong.nativeStrongest) return 'strongest';
      if (strong.nativeStrong) return 'strong';
    }
    return switching.effectiveProcessing.noiseSuppression ? 'standard' : 'off';
  }

  Future<void> dispose() async {
    await _captureReadings.cancel();
  }

  /// [enabled] false keeps metering and detecting voice; it only stops
  /// silencing the quiet frames.
  void setGate({required bool enabled, required double thresholdDb}) {
    _gateEnabled = enabled;
    if (_autoThreshold == null) {
      _gateThresholdDb = thresholdDb.clamp(kInputFloorDb, 0.0);
    }
    unawaited(apply());
  }

  /// Where the automatic threshold currently sits; emits only on a change
  /// worth sending to the native gate.
  Stream<double> get autoThresholds => _autoThresholds.stream;

  /// The threshold the native gate is using right now.
  double get thresholdDb => _gateThresholdDb;

  /// [enabled] hands the threshold to a [NoiseFloorEstimator] fed by the
  /// live level readings, starting from the current one; off keeps it where
  /// it ended up.
  void setAutoThreshold(bool enabled) {
    if (enabled == (_autoThreshold != null)) return;
    unawaited(_autoReadings?.cancel());
    _autoReadings = null;
    if (!enabled) {
      _autoThreshold = null;
      _host.refresh();
      return;
    }
    final estimator = _autoThreshold = NoiseFloorEstimator(
      initialThresholdDb: _gateThresholdDb,
    );
    _host.refresh();
    _autoReadings = gate.readings.listen((reading) {
      final next = estimator.add(reading.levelDb, interval: reading.step);
      if ((next - _gateThresholdDb).abs() < _kAutoThresholdStepDb) return;
      _gateThresholdDb = next;
      _autoThresholds.add(next);
      unawaited(apply());
    });
  }

  /// Whether a meter is on screen in a focused app; only then are readings taken at the display rate, otherwise every 100 ms for your own speaking ring, and not at all while the mic is closed.
  void setLevelDisplayed(bool displayed) {
    if (displayed == _levelDisplayed) return;
    _levelDisplayed = displayed;
    _host.refresh();
  }

  /// The slowest rate every consumer of a reading is happy with.
  void applyRate() => gate.setRate(_rate());

  InputGateRate _rate() {
    // The estimator reads the loudest frame of each poll, so it needs the same poll whether or not a meter is up.
    if (_levelDisplayed || (_autoThreshold != null && mic.open)) {
      return InputGateRate.display;
    }
    if (!mic.open) return InputGateRate.off;
    return InputGateRate.ring;
  }

  /// Softens shouts and caps sudden peaks on the microphone, where the
  /// host gates the input natively.
  void setEvenOutLoudSounds(bool enabled) {
    _evenOutLoudSounds = enabled;
    unawaited(apply());
  }

  /// Runs rnnoise on the microphone ahead of the gate, for keyboards, fans
  /// and room noise libwebrtc's own suppressor lets through; [strongest] adds
  /// DeepFilterNet, which costs more CPU.
  void setStrongNoiseSuppression(bool enabled, {bool strongest = false}) {
    final before = switching.effectiveProcessing;
    strong.setStrong(enabled, strongest: strongest);
    _host.refresh();
    unawaited(apply());
    // Our filter takes over from libwebrtc's own, which are fixed when the capture opens.
    if (switching.effectiveProcessing != before) {
      unawaited(_host.reopenCapture('strong noise suppression changed'));
    }
  }

  bool get studio => _studio;

  /// Studio lays over every step here and in libwebrtc without changing what was chosen for them.
  void setStudio(bool enabled) {
    if (enabled == _studio || !gate.supported) return;
    final before = switching.effectiveProcessing;
    _studio = enabled;
    _host.diag('voice-ns: studio ${enabled ? 'on' : 'off'}');
    _host.studioChanged(enabled);
    _host.refresh();
    unawaited(apply());
    if (switching.effectiveProcessing != before) {
      unawaited(_host.reopenCapture('studio microphone changed'));
    }
  }

  /// Gives the capture libwebrtc's own filters back when ours does not run, once per choice.
  Future<void> _fallBack() async {
    if (_studio) return;
    final before = switching.effectiveProcessing;
    if (!strong.fallBack()) return;
    unawaited(apply());
    if (switching.effectiveProcessing != before) {
      await _host.reopenCapture('strong noise suppression is not running');
    }
  }

  /// Whether one of our filters cleans the microphone, so the chain also lifts
  /// quiet speech itself: libwebrtc's auto gain and suppression ahead of the
  /// filter spoil what it keeps and what it removes.
  bool get levelsNatively =>
      !_studio && gate.supported && strong.nativeStrong && !strong.fellBack;

  /// Sends the current settings to the native gate.
  Future<void> apply() async {
    if (!_host.mayConfigure()) return;
    await gate.configure(
      enabled: _gateEnabled && !_studio,
      thresholdDb: _gateThresholdDb,
      dynamics: _evenOutLoudSounds && !_studio,
      strongNoiseSuppression: strong.nativeStrong && !_studio,
      strongestNoiseSuppression: strong.nativeStrongest && !_studio,
      levelAfterSuppression: levelsNatively,
    );
  }
}
