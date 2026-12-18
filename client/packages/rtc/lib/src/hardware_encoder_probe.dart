// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Asks the native side whether a hardware video encoder can be used.
library;

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter/services.dart';
import 'package:slimm_api/api.dart' show AppLog, LogTag;

enum HardwareEncoderStatus { available, unavailable, unknown }

class HardwareEncoderProbeResult {
  const HardwareEncoderProbeResult(this.status, [this.name]);

  const HardwareEncoderProbeResult.available(String this.name)
      : status = HardwareEncoderStatus.available;
  static const unavailable =
      HardwareEncoderProbeResult(HardwareEncoderStatus.unavailable);
  static const unknown =
      HardwareEncoderProbeResult(HardwareEncoderStatus.unknown);

  final HardwareEncoderStatus status;

  /// The encoder implementation name, only set when [status] is available.
  final String? name;
}

abstract interface class HardwareEncoderProbe {
  Future<HardwareEncoderProbeResult> probe();
}

/// The probe that reports nothing available, which keeps today's behaviour.
class UnavailableHardwareEncoderProbe implements HardwareEncoderProbe {
  const UnavailableHardwareEncoderProbe();

  @override
  Future<HardwareEncoderProbeResult> probe() async =>
      HardwareEncoderProbeResult.unavailable;
}

/// Asks the `slimm/hardware_encoder` channel on the flutter-webrtc fork.
///
/// A missing plugin or any error is "unavailable", and the answer is cached
/// for the app run because the encoder set does not change under us. The
/// first answer of the run is logged, so a debug log names the GPU encoder
/// even when the member never shared.
class ChannelHardwareEncoderProbe implements HardwareEncoderProbe {
  ChannelHardwareEncoderProbe([
    this._channel = const MethodChannel('slimm/hardware_encoder'),
  ]);

  final MethodChannel _channel;
  Future<HardwareEncoderProbeResult>? _cached;
  static bool _logged = false;

  @visibleForTesting
  static void resetLogged() => _logged = false;

  @override
  Future<HardwareEncoderProbeResult> probe() => _cached ??= _timed();

  /// The probe encodes real frames, so how long it took says how the encoder behaves.
  Future<HardwareEncoderProbeResult> _timed() async {
    final clock = Stopwatch()..start();
    final result = await _ask();
    return _log(result, clock.elapsed);
  }

  static HardwareEncoderProbeResult _log(
    HardwareEncoderProbeResult result,
    Duration took,
  ) {
    if (_logged) return result;
    _logged = true;
    // The encoder is the device's, so it goes to the on-screen account, not the session that asked.
    AppLog.scoped(
      () => null,
      () => AppLog.info(
          LogTag.voice,
          'Hardware video encoder: ${result.name ?? 'none'} '
          '(probe took ${took.inMilliseconds} ms)'),
    );
    return result;
  }

  Future<HardwareEncoderProbeResult> _ask() async {
    try {
      final reply = await _channel.invokeMapMethod<String, Object?>('probe');
      final name = reply?['name'];
      if (reply?['available'] == true && name is String && name.isNotEmpty) {
        return HardwareEncoderProbeResult.available(name);
      }
      return HardwareEncoderProbeResult.unavailable;
    } on MissingPluginException {
      return HardwareEncoderProbeResult.unavailable;
    } on Object catch (error, stack) {
      AppLog.swallowed(
        LogTag.voice,
        'probe the hardware video encoder',
        error,
        stack,
      );
      return HardwareEncoderProbeResult.unavailable;
    }
  }
}

/// The one probe a run shares, because answering it encodes real frames.
final HardwareEncoderProbe sharedHardwareEncoderProbe =
    ChannelHardwareEncoderProbe();
