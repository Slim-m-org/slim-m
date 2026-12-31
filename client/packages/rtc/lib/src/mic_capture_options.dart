// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The microphone's capture options, with the filters passed on in every browser case.
library;

// ignore_for_file: experimental_member_use

import 'package:flutter/foundation.dart' show kIsWeb, visibleForTesting;
import 'package:livekit_client/livekit_client.dart' as lk;

/// livekit_client 2.13.1 leaves the filters out in a browser once a microphone is chosen by id, so the browser's defaults ran whatever was set.
class MicCaptureOptions extends lk.AudioCaptureOptions {
  const MicCaptureOptions({
    super.deviceId,
    super.noiseSuppression,
    super.echoCancellation,
    super.autoGainControl,
    super.highPassFilter,
    super.echoCancellationMode,
    super.noiseSuppressionMode,
    super.autoGainControlMode,
    super.highPassFilterMode,
    super.voiceIsolation,
    super.typingNoiseDetection,
    super.stopAudioCaptureOnMute,
    super.processor,
  });

  MicCaptureOptions.from(lk.AudioCaptureOptions o)
      : this(
          deviceId: o.deviceId,
          noiseSuppression: o.noiseSuppression,
          echoCancellation: o.echoCancellation,
          autoGainControl: o.autoGainControl,
          highPassFilter: o.highPassFilter,
          echoCancellationMode: o.echoCancellationMode,
          noiseSuppressionMode: o.noiseSuppressionMode,
          autoGainControlMode: o.autoGainControlMode,
          highPassFilterMode: o.highPassFilterMode,
          voiceIsolation: o.voiceIsolation,
          typingNoiseDetection: o.typingNoiseDetection,
          stopAudioCaptureOnMute: o.stopAudioCaptureOnMute,
          processor: o.processor,
        );

  @override
  Map<String, dynamic> toMediaConstraintsMap() {
    final constraints = super.toMediaConstraintsMap();
    return kIsWeb ? withBrowserFilters(constraints) : constraints;
  }

  /// [constraints] with the filters named, unless livekit put them there.
  @visibleForTesting
  Map<String, dynamic> withBrowserFilters(Map<String, dynamic> constraints) =>
      constraints.containsKey('optional')
          ? constraints
          : {...constraints, ...browserFilters};

  Map<String, dynamic> get browserFilters => {
        'echoCancellation': echoCancellation,
        'noiseSuppression': noiseSuppression,
        'autoGainControl': autoGainControl,
        'voiceIsolation': noiseSuppression,
      };

  @override
  MicCaptureOptions copyWith({
    String? deviceId,
    bool? noiseSuppression,
    bool? echoCancellation,
    bool? autoGainControl,
    bool? highPassFilter,
    lk.AudioProcessingMode? echoCancellationMode,
    lk.AudioProcessingMode? noiseSuppressionMode,
    lk.AudioProcessingMode? autoGainControlMode,
    lk.AudioProcessingMode? highPassFilterMode,
    lk.AudioProcessingOptions? processing,
    bool? voiceIsolation,
    bool? typingNoiseDetection,
    bool? stopAudioCaptureOnMute,
    lk.TrackProcessor<lk.AudioProcessorOptions>? processor,
  }) =>
      MicCaptureOptions.from(super.copyWith(
        deviceId: deviceId,
        noiseSuppression: noiseSuppression,
        echoCancellation: echoCancellation,
        autoGainControl: autoGainControl,
        highPassFilter: highPassFilter,
        echoCancellationMode: echoCancellationMode,
        noiseSuppressionMode: noiseSuppressionMode,
        autoGainControlMode: autoGainControlMode,
        highPassFilterMode: highPassFilterMode,
        processing: processing,
        voiceIsolation: voiceIsolation,
        typingNoiseDetection: typingNoiseDetection,
        stopAudioCaptureOnMute: stopAudioCaptureOnMute,
        processor: processor,
      ));
}
