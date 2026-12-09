// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Whether a video encoder or decoder runs on the CPU, the GPU or end to end on the GPU.
library;

import 'call_stats.dart';

enum VideoCodecPath {
  /// A CPU codec such as libvpx or OpenH264.
  software,

  /// A GPU or media block does the codec, with frames copied across.
  hardware,

  /// Frames never touch the CPU. Only a native flag can say so.
  direct,

  /// The implementation string is not one we recognise.
  unknown,
}

const _softwareMarkers = ['libvpx', 'openh264', 'libaom', 'ffmpeg', 'dav1d'];
const _hardwareMarkers = [
  'nvenc',
  'nvdec',
  'amf',
  'qsv',
  'quicksync',
  'vaapi',
  'mediafoundation',
  'videotoolbox',
  'mediacodec',
];

/// Classifies one encoder or decoder.
///
/// [powerEfficient] true means hardware whatever the name says; false proves
/// nothing, so it never forces software. [direct] is the native zero-copy flag.
VideoCodecPath classifyVideoCodecPath({
  String? implementation,
  bool? powerEfficient,
  bool? direct,
}) {
  if (direct == true) return VideoCodecPath.direct;
  if (powerEfficient == true) return VideoCodecPath.hardware;
  final name = _innerName(implementation)?.toLowerCase();
  if (name == null) return VideoCodecPath.unknown;
  if (_hardwareMarkers.any(name.contains)) return VideoCodecPath.hardware;
  if (_softwareMarkers.any(name.contains)) return VideoCodecPath.software;
  final outer = implementation!.trim().toLowerCase();
  if (outer.startsWith('mediafoundation')) {
    return name == _microsoftSoftwareMft
        ? VideoCodecPath.software
        : VideoCodecPath.hardware;
  }
  return VideoCodecPath.unknown;
}

/// The friendly name of Windows' own CPU H.264 MFT; every other MFT the
/// wrapper opens was enumerated as hardware.
const _microsoftSoftwareMft = 'h264 encoder mft';

/// `SimulcastEncoderAdapter (NVENC, NVENC)` is `NVENC`; a bare name is itself.
String? _innerName(String? implementation) {
  final raw = implementation?.trim();
  if (raw == null || raw.isEmpty) return null;
  final open = raw.indexOf('(');
  if (open < 0) return raw;
  final inner = raw.substring(open + 1).split(RegExp(r'[,)]')).first.trim();
  return inner.isEmpty ? null : inner;
}

/// `GPU (NVENC H.264)`, or null when the path is unknown.
String? videoCodecPathLabel(VideoStreamStats s) {
  final path = s.codecPath;
  if (path == VideoCodecPath.unknown) return null;
  final head = switch (path) {
    VideoCodecPath.software => 'CPU',
    VideoCodecPath.hardware => 'GPU',
    _ => 'Direct',
  };
  final detail = [
    _innerName(s.implementation),
    _codecName(s.codec),
  ].nonNulls.join(' ');
  return detail.isEmpty ? head : '$head ($detail)';
}

String? _codecName(String? codec) =>
    codec == null ? null : (codec == 'H264' ? 'H.264' : codec);

extension VideoStreamCodecPath on VideoStreamStats {
  VideoCodecPath get codecPath => classifyVideoCodecPath(
        implementation: implementation,
        powerEfficient: powerEfficient,
        direct: direct,
      );

  /// True while the encoder is lowering quality because the CPU cannot keep up.
  bool get cpuLimited => limitationReason == 'cpu';
}
