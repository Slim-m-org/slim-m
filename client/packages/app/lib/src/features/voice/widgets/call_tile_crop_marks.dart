// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Where a call tile lays its avatar and name over its picture, drawn in the
/// frame that picture is cropped in.
library;

import 'package:flutter/material.dart';
import 'package:slimm_design_system/design_system.dart';

import 'call_participant_tiles.dart';
import 'call_tile_parts.dart';
import 'video_label_pill.dart';

/// Fills a frame of [kCallTilePictureAspect] with marks in a tile's own proportions.
class CallTileCropMarks extends StatelessWidget {
  const CallTileCropMarks({super.key});

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    const tileHeight = kCallTileMaxWidth / kCallTilePictureAspect;
    final layout = CallTileLayout.of(
      width: kCallTileMaxWidth,
      height: tileHeight,
      hasCaption: false,
      touch: false,
      marks: const [],
    );
    return LayoutBuilder(
      builder: (context, box) {
        final scale = box.maxHeight / tileHeight;
        final avatar = layout.avatarSize * scale;
        return Stack(
          children: [
            Positioned(
              left: (box.maxWidth - avatar) / 2,
              top: ((tileHeight - layout.labelBand) * scale - avatar) / 2,
              width: avatar,
              height: avatar,
              child: DecoratedBox(
                key: const Key('crop-avatar-mark'),
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: tokens.surfaceBase.withValues(alpha: 0.35),
                  border: Border.all(color: tokens.textPrimary, width: 1.5),
                ),
              ),
            ),
            Positioned(
              left: 0,
              right: 0,
              bottom: AppSpacing.s12 * scale,
              child: Center(
                child: VideoLabelPill(
                  child: Text(
                    'Name',
                    style: AppText.caption.copyWith(color: tokens.textPrimary),
                  ),
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}
