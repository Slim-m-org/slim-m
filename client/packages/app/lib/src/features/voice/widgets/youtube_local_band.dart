// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The band that says this viewer went their own way in a YouTube party and
/// offers the room again; the stage and its full screen both draw it.
library;

import 'package:flutter/material.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../../format.dart' show formatPlaybackTime;

/// This viewer paused, played or seeked on their own; the room carries on.
class YoutubeLocalBand extends StatelessWidget {
  const YoutubeLocalBand({
    super.key,
    required this.roomAt,
    required this.onRejoin,
  });

  final Duration roomAt;
  final VoidCallback onRejoin;

  @override
  Widget build(BuildContext context) => Container(
    constraints: const BoxConstraints(minHeight: AppSizes.rowTouch),
    padding: const EdgeInsets.symmetric(
      horizontal: AppSpacing.s12,
      vertical: AppSpacing.s8,
    ),
    color: Colors.black87,
    child: Row(
      spacing: AppSpacing.s12,
      children: [
        Expanded(
          child: Text(
            youtubeLocalLine(roomAt),
            style: AppText.caption.copyWith(color: Colors.white),
          ),
        ),
        AppButton(
          label: 'Rejoin the room',
          variant: AppButtonVariant.primary,
          size: AppButtonSize.sm,
          onPressed: onRejoin,
        ),
      ],
    ),
  );
}

String youtubeLocalLine(Duration roomAt) =>
    'Watching on your own, the room is at ${formatPlaybackTime(roomAt)}';
