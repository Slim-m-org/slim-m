// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The marks over a share opened full screen: drawn on a remote one, with the tools in the dock, and only shown on the sharer's own.
library;

import 'package:flutter/material.dart';

import '../../canvas/widgets/local_share_marks.dart';
import '../../canvas/widgets/screen_annotate_layer.dart';
import '../providers/share_zoom_controller.dart';

/// Fills the stage exactly as the video does, so a mark lands where the sharer's screen is.
class FullscreenShareAnnotate extends StatelessWidget {
  const FullscreenShareAnnotate({
    super.key,
    required this.sharerId,
    required this.sharerName,
    required this.zoom,
    this.isLocal = false,
  });

  final String sharerId;
  final String sharerName;
  final ShareZoomController zoom;

  /// The sharer looking at their own share.
  final bool isLocal;

  @override
  Widget build(BuildContext context) => Positioned.fill(
    child: LayoutBuilder(
      builder: (context, box) => Stack(
        clipBehavior: Clip.none,
        children: [
          if (isLocal)
            LocalShareMarks(
              key: const ValueKey('fullscreen-marks'),
              sharerId: sharerId,
              sharerName: sharerName,
              tileRect: Offset.zero & box.biggest,
              zoom: zoom,
            )
          else
            ScreenAnnotateLayer(
              key: const ValueKey('fullscreen-annotate'),
              sharerId: sharerId,
              sharerName: sharerName,
              tileRect: Offset.zero & box.biggest,
              zoom: zoom,
              shareToolState: true,
              toolbar: false,
            ),
        ],
      ),
    ),
  );
}
