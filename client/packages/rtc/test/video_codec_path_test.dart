// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Mapping WebRTC encoder and decoder names to CPU, GPU or direct.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_rtc/rtc.dart';

VideoCodecPath _of(String? name, {bool? efficient, bool? direct}) =>
    classifyVideoCodecPath(
      implementation: name,
      powerEfficient: efficient,
      direct: direct,
    );

void main() {
  test('software codecs are CPU', () {
    for (final name in [
      'libvpx',
      'OpenH264',
      'libaom',
      'FFmpeg',
      'dav1d',
      'SimulcastEncoderAdapter (libvpx, libvpx)',
    ]) {
      expect(_of(name), VideoCodecPath.software, reason: name);
    }
  });

  test('platform and vendor codecs are GPU', () {
    for (final name in [
      'NVENC',
      'VideoToolbox',
      'MediaCodec',
      'SimulcastEncoderAdapter (NVENC, NVENC)',
    ]) {
      expect(_of(name), VideoCodecPath.hardware, reason: name);
    }
  });

  test('a Windows MediaFoundation encoder is read by the MFT it opened', () {
    for (final name in [
      'MediaFoundation (NVIDIA H.264 Encoder MFT)',
      'MediaFoundation (AMDh264Encoder)',
      'MediaFoundation (Intel\u00ae Quick Sync Video H.264 Encoder MFT)',
      'MediaFoundation',
    ]) {
      expect(_of(name), VideoCodecPath.hardware, reason: name);
    }
    expect(_of('MediaFoundation (H264 Encoder MFT)'), VideoCodecPath.software);
  });

  test('power efficient means hardware, false proves nothing', () {
    expect(_of('libvpx', efficient: true), VideoCodecPath.hardware);
    expect(_of('ExternalDecoder', efficient: true), VideoCodecPath.hardware);
    expect(_of('ExternalDecoder', efficient: false), VideoCodecPath.unknown);
    expect(_of('libvpx', efficient: false), VideoCodecPath.software);
  });

  test('unknown or missing names classify as unknown', () {
    expect(_of(null), VideoCodecPath.unknown);
    expect(_of(''), VideoCodecPath.unknown);
    expect(_of('ExternalDecoder'), VideoCodecPath.unknown);
    expect(_of('SomethingNew'), VideoCodecPath.unknown);
  });

  test('only the native flag produces direct', () {
    expect(_of('NVENC', direct: true), VideoCodecPath.direct);
    expect(_of('NVENC', direct: false), VideoCodecPath.hardware);
  });

  test('the label names the path, the codec and the implementation', () {
    const gpu = VideoStreamStats(
      id: 'o',
      implementation: 'SimulcastEncoderAdapter (NVENC, NVENC)',
      codec: 'H264',
    );
    const cpu = VideoStreamStats(
      id: 'i',
      implementation: 'libvpx',
      codec: 'VP8',
      limitationReason: 'cpu',
    );
    expect(videoCodecPathLabel(gpu), 'GPU (NVENC H.264)');
    expect(videoCodecPathLabel(cpu), 'CPU (libvpx VP8)');
    expect(cpu.cpuLimited, isTrue);
    expect(videoCodecPathLabel(const VideoStreamStats(id: 'x')), isNull);
  });

  test('a report carries the implementation into the stream', () {
    final sample = parseVideoStats(
      const [
        StatsEntry(
          type: 'inbound-rtp',
          id: 'in',
          values: {
            'kind': 'video',
            'decoderImplementation': 'VideoToolbox',
            'powerEfficientDecoder': true,
          },
        ),
      ],
      identity: 'u',
      name: 'U',
      source: CallStatsSource.screenShare,
      local: false,
    );
    expect(sample.streams.single.codecPath, VideoCodecPath.hardware);
  });
}
