// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A video's frame in the video's shape, with the lines that go under it.
library;

import 'package:flutter/widgets.dart';

import 'inline_video_box.dart';

class InlineVideoRoom extends StatelessWidget {
  const InlineVideoRoom({
    super.key,
    required this.pixels,
    required this.learnedInView,
    required this.frame,
    required this.below,
  });

  /// The size the room is laid out for, null while nobody has said it.
  final Size? pixels;

  /// A size learned while somebody is looking. The frame takes that shape
  /// inside the height it already has, so nothing around it moves.
  final Size? learnedInView;

  final Widget frame;
  final List<Widget> below;

  @override
  Widget build(BuildContext context) {
    final windowHeight = MediaQuery.sizeOf(context).height;
    return LayoutBuilder(
      builder: (context, constraints) {
        final room = inlineVideoBox(
          pixels: pixels,
          maxWidth: constraints.maxWidth,
          windowHeight: windowHeight,
        );
        final learned = learnedInView;
        final box = learned == null
            ? room
            : inlineVideoBox(
                pixels: learned,
                maxWidth: constraints.maxWidth,
                windowHeight: windowHeight,
                heightLimit: room.height,
              );
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            SizedBox.fromSize(size: box, child: frame),
            ...below,
            if (room.height > box.height)
              SizedBox(height: room.height - box.height),
          ],
        );
      },
    );
  }
}
