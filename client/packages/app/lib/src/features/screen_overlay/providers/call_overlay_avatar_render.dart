// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Bakes one person's picture, round or square as their avatar is, for the call panel, as a PNG the runner draws as is (decision 0096).
library;

import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:slimm_api/api.dart' show AppLog, LogTag;
import 'package:slimm_design_system/design_system.dart'
    show
        AppAvatarGeometry,
        AppFonts,
        AppRadii,
        AppWeights,
        avatarTintFromColour,
        avatarTintInk,
        initialsFor;

/// Pixels per side: twice the 24 logical pixels the panel draws it at.
const callOverlayAvatarEdge = 48;

/// Largest side the source picture is decoded at before it is scaled into the disc.
const _decodeEdge = callOverlayAvatarEdge * 2;

/// A PNG of [picture] centre-cropped to a circle or a [square], or a tinted one with [name]'s initials when there is none or it will not decode.
Future<Uint8List> renderOverlayAvatar({
  required String name,
  required ui.Color colour,
  Uint8List? picture,
  bool square = false,
}) async {
  final photo = picture == null ? null : await _decode(picture);
  try {
    return await _bake(photo, name, colour, square);
  } finally {
    photo?.dispose();
  }
}

Future<Uint8List> _bake(
  ui.Image? photo,
  String name,
  ui.Color colour,
  bool square,
) async {
  const side = callOverlayAvatarEdge * 1.0;
  // Twice the control radius, as the picture is baked at twice its drawn size.
  final radius = square ? AppRadii.control * 2 : side / 2;
  final recorder = ui.PictureRecorder();
  final canvas = ui.Canvas(recorder)
    ..clipRRect(
      ui.RRect.fromRectAndRadius(
        const ui.Rect.fromLTWH(0, 0, side, side),
        ui.Radius.circular(radius),
      ),
    );
  if (photo != null) {
    _paintPhoto(canvas, photo);
  } else {
    _paintInitials(canvas, name, colour);
  }
  final recorded = recorder.endRecording();
  final ui.Image baked;
  try {
    baked = await recorded.toImage(
      callOverlayAvatarEdge,
      callOverlayAvatarEdge,
    );
  } finally {
    recorded.dispose();
  }
  final ByteData? png;
  try {
    png = await baked.toByteData(format: ui.ImageByteFormat.png);
  } finally {
    baked.dispose();
  }
  if (png == null) throw StateError('The overlay avatar did not encode.');
  return png.buffer.asUint8List();
}

Future<ui.Image?> _decode(Uint8List bytes) async {
  try {
    final codec = await ui.instantiateImageCodec(
      bytes,
      targetWidth: _decodeEdge,
    );
    final frame = await codec.getNextFrame();
    codec.dispose();
    return frame.image;
  } on Exception catch (error, stack) {
    AppLog.swallowed(
      LogTag.ui,
      'An avatar would not decode for the call overlay; drawing initials',
      error,
      stack,
    );
    return null;
  }
}

void _paintPhoto(ui.Canvas canvas, ui.Image photo) {
  final square = (photo.width < photo.height ? photo.width : photo.height)
      .toDouble();
  canvas.drawImageRect(
    photo,
    ui.Rect.fromCenter(
      center: ui.Offset(photo.width / 2, photo.height / 2),
      width: square,
      height: square,
    ),
    const ui.Rect.fromLTWH(
      0,
      0,
      callOverlayAvatarEdge * 1.0,
      callOverlayAvatarEdge * 1.0,
    ),
    ui.Paint()..filterQuality = ui.FilterQuality.high,
  );
}

void _paintInitials(ui.Canvas canvas, String name, ui.Color colour) {
  const side = callOverlayAvatarEdge * 1.0;
  canvas.drawColor(avatarTintFromColour(colour), ui.BlendMode.src);
  final initials = initialsFor(name);
  if (initials.isEmpty) return;
  const geometry = AppAvatarGeometry(side);
  final paragraph =
      (ui.ParagraphBuilder(
              ui.ParagraphStyle(
                textAlign: ui.TextAlign.center,
                maxLines: 1,
                fontFamily: AppFonts.mono,
                fontSize: geometry.initialsFontSize,
                fontWeight: AppWeights.medium,
                height: 1,
              ),
            )
            ..pushStyle(ui.TextStyle(color: avatarTintInk))
            ..addText(initials))
          .build()
        ..layout(const ui.ParagraphConstraints(width: side));
  canvas.drawParagraph(paragraph, ui.Offset(0, (side - paragraph.height) / 2));
}
