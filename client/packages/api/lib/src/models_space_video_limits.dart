// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
library;

/// The space's limits on outgoing video, `GET`/`PATCH /space/video-limits`.
class SpaceVideoLimits {
  const SpaceVideoLimits({this.codec = 'auto', this.maxBitrateKbps = 0});

  factory SpaceVideoLimits.fromJson(Map<String, dynamic> json) =>
      SpaceVideoLimits(
        codec: json['codec'] as String? ?? 'auto',
        maxBitrateKbps: json['max_bitrate_kbps'] as int? ?? 0,
      );

  /// `auto`, `software` or `h264`.
  final String codec;

  /// The most a video track may publish at, in kbps; 0 leaves it automatic.
  final int maxBitrateKbps;

  Map<String, dynamic> toJson() => {
        'codec': codec,
        'max_bitrate_kbps': maxBitrateKbps,
      };

  SpaceVideoLimits copyWith({String? codec, int? maxBitrateKbps}) =>
      SpaceVideoLimits(
        codec: codec ?? this.codec,
        maxBitrateKbps: maxBitrateKbps ?? this.maxBitrateKbps,
      );

  @override
  bool operator ==(Object other) =>
      other is SpaceVideoLimits &&
      other.codec == codec &&
      other.maxBitrateKbps == maxBitrateKbps;

  @override
  int get hashCode => Object.hash(codec, maxBitrateKbps);
}
