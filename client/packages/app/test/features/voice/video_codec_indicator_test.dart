// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The CPU or GPU icon on a live share.
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/voice/widgets/video_codec_indicator.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_rtc/rtc.dart';

import '../../support/async_wait.dart';
import '../../support/mid_flight_capture.dart';

CallStatsSampler _sampler(Map<String, Object?> values, {required bool local}) =>
    CallStatsSampler(
      targets: () => [
        CallStatsTarget(
          identity: 'u2',
          name: 'Bo',
          source: CallStatsSource.screenShare,
          local: local,
          fetch: () async => [
            StatsEntry(
              type: local ? 'outbound-rtp' : 'inbound-rtp',
              id: 'rtp',
              values: {'kind': 'video', 'frameHeight': 1080, ...values},
            ),
          ],
        ),
      ],
    );

Widget _host(CallStatsSampler sampler, {required bool local}) => MaterialApp(
  theme: ThemeData(extensions: const [AppTokens.dark]),
  home: Scaffold(
    body: Center(
      child: SizedBox(
        width: 360,
        child: VideoCodecIndicator(
          sampler: sampler,
          identity: 'u2',
          local: local,
        ),
      ),
    ),
  ),
);

Finder _icon(IconData icon) => find.byIcon(icon);

void main() {
  testWidgets('a viewer sees the decode path once a sample lands', (
    tester,
  ) async {
    final sampler = _sampler({'decoderImplementation': 'libvpx'}, local: false);
    await tester.pumpWidget(_host(sampler, local: false));
    expect(_icon(AppIcons.codecCpu), findsNothing);
    await waitUntil(tester, () => sampler.latest.isNotEmpty);
    await tester.pump();
    await expectSettled(tester, 'codec-indicator-decode', allowNoText: true);
    expect(tester.getSize(_icon(AppIcons.codecCpu)), const Size(16, 16));
    expect(find.text('CPU limited'), findsNothing);
    // The viewer's own decoder, so it must not read as the sender's encoder.
    expect(find.byTooltip('Decoded here: CPU (libvpx)'), findsOneWidget);
    expect(find.bySemanticsLabel('Decoded here: CPU (libvpx)'), findsOneWidget);
    await sampler.dispose();
  });

  testWidgets('a sender on the GPU with a CPU limit says so', (tester) async {
    final sampler = _sampler({
      'encoderImplementation': 'NVENC',
      'qualityLimitationReason': 'cpu',
    }, local: true);
    await tester.pumpWidget(_host(sampler, local: true));
    await waitUntil(tester, () => sampler.latest.isNotEmpty);
    await tester.pump();
    await expectSettled(tester, 'codec-indicator-encode');
    expect(find.text('CPU limited'), findsOneWidget);
    expect(
      find.byTooltip('Encoding: GPU (NVENC). CPU limited'),
      findsOneWidget,
    );
    expect(
      find.bySemanticsLabel('Encoding: GPU (NVENC), CPU limited'),
      findsOneWidget,
    );
    await sampler.dispose();
  });

  testWidgets('an unknown implementation shows nothing', (tester) async {
    final sampler = _sampler({
      'decoderImplementation': 'SomethingNew',
    }, local: false);
    await tester.pumpWidget(_host(sampler, local: false));
    await waitUntil(tester, () => sampler.latest.isNotEmpty);
    await tester.pump();
    for (final icon in [
      AppIcons.codecCpu,
      AppIcons.codecGpu,
      AppIcons.codecDirect,
    ]) {
      expect(_icon(icon), findsNothing);
    }
    await sampler.dispose();
  });
}
