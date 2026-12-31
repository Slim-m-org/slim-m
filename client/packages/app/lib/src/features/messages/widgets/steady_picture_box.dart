// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Keeps an inline image's place at its own size while its file is read again
/// or its pixels are decoded, so scrolling back to it moves nothing.
library;

import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/widgets.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../../providers/image_header_size.dart';
import 'attachment_types.dart';

/// The room a lone inline image may take. A 1 px image is still something to
/// see and tap, so it never shrinks below a fingertip.
const kInlineImageBox = BoxConstraints(
  minWidth: AppSizes.rowTouch,
  minHeight: AppSizes.rowTouch,
  maxWidth: kInlineImageMax,
  maxHeight: kInlineImageMax,
);

/// The sizes of the inline images seen lately: an attachment carries none.
final _seen = <String, Size>{};

/// Several long channels' worth, at a few dozen bytes each.
const _maxSeen = 4096;

/// The size the image [id] had when it was last here, or null.
Size? seenPictureSize(String id) => _seen[id];

/// The size [bytes] are drawn at once decoded [decodeWidth] wide, remembered
/// for [id]; null where the file does not say.
Size? rememberPictureSize(
  String id,
  Uint8List bytes, {
  required int decodeWidth,
}) {
  final declared = declaredImageSize(bytes);
  if (declared == null || declared.width < 1 || declared.height < 1) {
    return null;
  }
  final shrink = math.min(1.0, decodeWidth / declared.width);
  final size = Size(declared.width * shrink, declared.height * shrink);
  _seen.remove(id);
  _seen[id] = size;
  if (_seen.length > _maxSeen) _seen.remove(_seen.keys.first);
  return size;
}

/// [child] in the room an image of [size] takes under the same constraints.
class SteadyPictureBox extends StatelessWidget {
  const SteadyPictureBox({super.key, required this.size, required this.child});

  /// [child] alone where the [size] is not known.
  static Widget maybe({required Size? size, required Widget child}) =>
      size == null ? child : SteadyPictureBox(size: size, child: child);

  final Size size;
  final Widget child;

  @override
  Widget build(BuildContext context) =>
      CustomSingleChildLayout(delegate: _AsPicture(size), child: child);
}

class _AsPicture extends SingleChildLayoutDelegate {
  const _AsPicture(this.picture);

  final Size picture;

  @override
  Size getSize(BoxConstraints constraints) =>
      constraints.constrainSizeAndAttemptToPreserveAspectRatio(picture);

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) =>
      BoxConstraints.tight(getSize(constraints));

  @override
  bool shouldRelayout(_AsPicture oldDelegate) => oldDelegate.picture != picture;
}
