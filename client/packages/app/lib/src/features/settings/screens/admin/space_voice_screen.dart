// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The Space's call settings, on the Calls page: what happens in a call, its
/// transcripts, and what video may cost.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../providers/admin_providers.dart';
import '../../widgets/settings_disclosure.dart';
import '../../widgets/settings_section_header.dart';
import 'in_calls_card.dart';
import 'screen_share_quality_row.dart';
import 'transcripts_card.dart';
import 'uplink_test_rows.dart';
import 'video_limits_rows.dart';

/// On the folded row, for a test or a snapshot to open it by.
const videoConnectionFoldKey = Key('video-and-connection');

class SpaceVoicePane extends StatelessWidget {
  const SpaceVoicePane({super.key});

  @override
  Widget build(BuildContext context) => const Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [InCallsCard(), TranscriptsCard(), _VideoCard()],
  );
}

class _VideoCard extends ConsumerWidget {
  const _VideoCard();

  @override
  Widget build(BuildContext context, WidgetRef ref) => SettingsSectionCard(
    children: [
      const ScreenShareQualityRow(),
      SettingsDisclosure(
        title: 'Video and connection',
        toggleKey: videoConnectionFoldKey,
        searchLabels: const {'Codec', 'Maximum bitrate', 'Test uplink'},
        summary: videoLimitsSummary(
          ref.watch(spaceVideoLimitsProvider).valueOrNull,
        ),
        children: const [VideoLimitsRows(), UplinkTestRows()],
      ),
    ],
  );
}
