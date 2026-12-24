// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The draw-on-their-screen layer over a remote share opened full screen; its tools sit in the dock.
library;

import 'package:flutter/material.dart';

import '../../canvas/widgets/screen_annotate_layer.dart';
import '../providers/share_zoom_controller.dart';

/// Fills the stage exactly as the video does, so a mark lands where the sharer's screen is.
class FullscreenShareAnnotate extends StatelessWidget {
  const FullscreenShareAnnotate({
    super.key,
    required this.sharerId,
    required this.sharerName,
    required this.zoom,
  });

  final String sharerId;
  final String sharerName;
  final ShareZoomController zoom;

  @override
  Widget build(BuildContext context) => Positioned.fill(
    child: LayoutBuilder(
      builder: (context, box) => Stack(
        clipBehavior: Clip.none,
        children: [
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
