// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The call stats panel: an empty state outside a call, live numbers inside
/// one, and wording that matches the sample.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/voice/providers/voice_controller.dart';
import 'package:slimm_app/src/features/voice/screens/call_stats_screen.dart';
import 'package:slimm_app/src/features/voice/widgets/call_stats_lines.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_rtc/rtc.dart';

import 'call_stats_harness.dart';
import 'voice_settings_screen_harness.dart';
import '../../support/async_wait.dart';

const _sample = VideoStatsSample(
  identity: 'u2',
  name: 'Bo',
  source: CallStatsSource.screenShare,
  local: false,
  streams: [
    VideoStreamStats(
      id: 'in-1',
      width: 1920,
      height: 1080,
      fps: 59.6,
      bitrateBps: 4200000,
      codec: 'VP8',
      implementation: 'libvpx',
      freezeCount: 2,
      freezeSeconds: 1.5,
      framesDropped: 7,
      jitterMs: 10,
    ),
  ],
  transport: TransportStats(rttMs: 42, localType: 'host', protocol: 'udp'),
);

/// The panel's height with these two tracks before the numbers were grouped into one card.
const _previousTwoTrackHeight = 293.0;

void main() {
  testWidgets('outside a call it says so and starts no sampling', (
    tester,
  ) async {
    var asked = 0;
    final session = FakeSettingsSession()
      ..callStats = CallStatsSampler(
        targets: () {
          asked++;
          return const [];
        },
      );
    await tester.pumpWidget(callStatsScreenFor(session));
    await tester.pumpAndSettle();

    expect(find.text('Join a call to see its stats.'), findsOneWidget);
    expect(session.callStats.running, isFalse);
    expect(asked, 0);
  });

  testWidgets('in a call it shows the sampled numbers', (tester) async {
    final session = FakeSettingsSession()
      ..callStats = CallStatsSampler(
        targets: () => [
          CallStatsTarget(
            identity: 'u2',
            name: 'Bo',
            source: CallStatsSource.screenShare,
            local: false,
            fetch: () async => const [
              StatsEntry(
                type: 'inbound-rtp',
                id: 'in-1',
                values: {
                  'kind': 'video',
                  'frameWidth': 1920,
                  'frameHeight': 1080,
                  'framesPerSecond': 59.6,
                  'freezeCount': 2,
                },
              ),
            ],
          ),
        ],
      );
    await tester.pumpWidget(callStatsScreenFor(session));
    await tester.pumpAndSettle();
    final controller = ProviderScope.containerOf(
      tester.element(find.byType(CallStatsScreen)),
    ).read(voiceControllerProvider.notifier);
    await controller.join('channel-1');
    await tester.pumpAndSettle();
    expect(session.callStats.running, isTrue);

    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 100)),
    );
    await tester.pump();

    expect(find.text('Bo, screen share'), findsOneWidget);
    expect(find.textContaining('1920x1080 60 fps'), findsOneWidget);
    await controller.leave();
    await tester.pumpWidget(const SizedBox());
    expect(session.callStats.running, isFalse);
  });

  testWidgets('the log toggle flips the sampler while in a call', (
    tester,
  ) async {
    final session = FakeSettingsSession()
      ..callStats = CallStatsSampler(targets: () => const []);
    await tester.pumpWidget(callStatsScreenFor(session));
    await tester.pumpAndSettle();
    final controller = ProviderScope.containerOf(
      tester.element(find.byType(CallStatsScreen)),
    ).read(voiceControllerProvider.notifier);
    await controller.join('channel-1');
    await tester.pumpAndSettle();
    expect(session.callStats.logging, isFalse);
    expect(find.text('Log every sample'), findsOneWidget);

    await tester.tap(find.byType(AppToggle));
    await tester.pumpAndSettle();
    expect(session.callStats.logging, isTrue);

    await tester.tap(find.byType(AppToggle));
    await tester.pumpAndSettle();
    expect(session.callStats.logging, isFalse);

    await controller.leave();
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('the panel is compact: one row per track, one shared route', (
    tester,
  ) async {
    final session = FakeSettingsSession()
      ..callStats = CallStatsSampler(
        targets: () => [
          for (final id in ['u2', 'u3'])
            CallStatsTarget(
              identity: id,
              name: id,
              source: CallStatsSource.camera,
              local: false,
              fetch: () async => const [
                StatsEntry(
                  type: 'inbound-rtp',
                  id: 'in-1',
                  values: {
                    'kind': 'video',
                    'frameWidth': 1280,
                    'frameHeight': 720,
                    'framesPerSecond': 30,
                    'freezeCount': 1,
                  },
                ),
              ],
            ),
        ],
      );
    await tester.pumpWidget(callStatsScreenFor(session));
    final controller = ProviderScope.containerOf(
      tester.element(find.text('Call stats')),
    ).read(voiceControllerProvider.notifier);
    await controller.join('channel-1');
    await waitUntil(
      tester,
      () => controller.state.state == VoiceSessionState.connected,
    );
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 100)),
    );
    await tester.pump();

    expect(find.text('u2, camera'), findsOneWidget);
    expect(find.text('u3, camera'), findsOneWidget);
    final height = tester.getSize(
      find.byKey(const ValueKey('call-stats-panel')),
    );
    expect(height.height, lessThan(_previousTwoTrackHeight * 0.9));
    await controller.leave();
    await tester.pumpWidget(const SizedBox());
  });

  group('wording', () {
    test('titles name who is sending what', () {
      expect(callStatsTitle(_sample), 'Bo, screen share');
    });

    test('a received stream reports size, rate, codec and trouble', () {
      expect(callStatsStreamLines(_sample.streams.single, local: false), [
        '1920x1080 60 fps  4.20 Mbps  VP8',
        'Decoded here: CPU (libvpx VP8)  jitter 10 ms',
        '2 freezes (1.5 s)  7 frames dropped',
      ]);
    });

    test('a sent layer names the reason it is held back', () {
      const layer = VideoStreamStats(
        id: 'out-1',
        rid: 'f',
        width: 1280,
        height: 720,
        fps: 15,
        bitrateBps: 900000,
        targetBitrateBps: 1700000,
        implementation: 'NVENC',
        codec: 'H264',
        limitationReason: 'bandwidth',
        limitationResolutionChanges: 3,
      );
      expect(callStatsStreamLines(layer, local: true), [
        'layer f  1280x720 15 fps  0.90 Mbps of 1.70 Mbps  H264',
        'Encoding: GPU (NVENC H.264)',
        'lowered automatically, the connection cannot carry more  3 size changes',
      ]);
    });

    test(
      'a sent layer shows the loss, jitter and round trip the viewer saw',
      () {
        final sample = parseVideoStats(
          const [
            StatsEntry(
              type: 'outbound-rtp',
              id: 'out-1',
              values: {'kind': 'video', 'frameWidth': 1280, 'frameHeight': 720},
            ),
            StatsEntry(
              type: 'remote-inbound-rtp',
              id: 'echo-1',
              values: {
                'localId': 'out-1',
                'fractionLost': 0.012,
                'jitter': 0.004,
                'roundTripTime': 0.031,
              },
            ),
          ],
          identity: 'me',
          name: 'Me',
          source: CallStatsSource.screenShare,
          local: true,
        );
        expect(callStatsStreamLines(sample.streams.single, local: true), [
          '1280x720',
          'loss 1.2%  jitter 4 ms  rtt 31 ms',
        ]);
      },
    );

    test('an idle layer says not sending instead of empty numbers', () {
      const idle = VideoStreamStats(
        id: 'out-2',
        rid: 'h',
        bitrateBps: 0,
        codec: 'VP8',
        active: false,
      );
      expect(
        callStatsStreamLines(idle, local: true).first,
        'layer h  not sending',
      );
    });

    test('a stream with no numbers yet says it is waiting', () {
      const fresh = VideoStreamStats(id: 'out-3', rid: 'q');
      expect(
        callStatsStreamLines(fresh, local: true).first,
        'layer q  waiting for data',
      );
    });

    test('counts of one are singular', () {
      const one = VideoStreamStats(
        id: 'out-4',
        width: 640,
        height: 360,
        fps: 30,
        bitrateBps: 500000,
        pliCount: 1,
        limitationResolutionChanges: 1,
      );
      expect(
        callStatsStreamLines(one, local: true).last,
        '1 size change  1 keyframe request',
      );
      const received = VideoStreamStats(
        id: 'in-4',
        freezeCount: 1,
        framesDropped: 1,
        packetsLost: 1,
      );
      expect(
        callStatsStreamLines(received, local: false),
        contains('1 freeze (0.0 s)  1 frame dropped'),
      );
    });

    test('a received stream shows its loss as a share of the packets', () {
      final sample = parseVideoStats(
        const [
          StatsEntry(
            type: 'inbound-rtp',
            id: 'in-1',
            values: {'kind': 'video', 'packetsLost': 5, 'packetsReceived': 495},
          ),
        ],
        identity: 'u2',
        name: 'Bo',
        source: CallStatsSource.camera,
        local: false,
      );
      expect(
        callStatsStreamLines(sample.streams.single, local: false),
        contains('loss 1.0%'),
      );
    });

    test('the connection rows say direct or relayed, with the round trip', () {
      expect(callStatsConnectionRows(const [], const []), isEmpty);
      expect(callStatsConnectionRows(const [_sample], const []), [
        (label: 'Route', value: 'Direct  host  udp'),
        (label: 'Round trip', value: '42 ms'),
      ]);
      const relayed = VideoStatsSample(
        identity: 'u3',
        name: 'Cy',
        source: CallStatsSource.camera,
        local: false,
        streams: [],
        transport: TransportStats(
          rttMs: 80,
          availableOutgoingBps: 2500000,
          localType: 'relay',
          protocol: 'tcp',
        ),
      );
      expect(callStatsConnectionRows(const [relayed], const []), [
        (label: 'Route', value: 'Relayed via TURN  relay  tcp'),
        (label: 'Round trip', value: '80 ms'),
        (label: 'Can send', value: '2.50 Mbps'),
      ]);
    });
  });
}
