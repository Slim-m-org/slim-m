// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The small picture beside a screen or window in the source picker.
library;

import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform;
import 'package:flutter/material.dart';
import 'package:slimm_rtc/rtc.dart';

const _pictureSize = Size(48, 28);

/// Only the Linux capturer sends pictures; the other pickers keep their icons.
bool get _hasPictures => defaultTargetPlatform == TargetPlatform.linux;

/// [ShareSourcePicture] for a picker row, or null where rows show an icon.
Widget Function(ScreenShareSource source, Widget icon)? get sharePictureOf =>
    _hasPictures
    ? (source, icon) => ShareSourcePicture(sourceId: source.id, icon: icon)
    : null;

/// What [sourceId] looked like when the picker opened, and [icon] until that is known.
class ShareSourcePicture extends StatelessWidget {
  const ShareSourcePicture({
    super.key,
    required this.sourceId,
    required this.icon,
  });

  final String sourceId;
  final Widget icon;

  @override
  Widget build(BuildContext context) {
    final pixels = MediaQuery.devicePixelRatioOf(context);
    return SizedBox.fromSize(
      size: _pictureSize,
      child: ValueListenableBuilder(
        valueListenable: shareSourcePictures,
        builder: (context, pictures, _) {
          final picture = pictures[sourceId];
          if (picture == null) return Center(child: icon);
          return Image(
            image: ResizeImage(
              MemoryImage(picture),
              width: (_pictureSize.width * pixels).round(),
              height: (_pictureSize.height * pixels).round(),
              policy: ResizeImagePolicy.fit,
            ),
            fit: BoxFit.contain,
            filterQuality: FilterQuality.medium,
            gaplessPlayback: true,
            errorBuilder: (_, _, _) => Center(child: icon),
          );
        },
      ),
    );
  }
}
