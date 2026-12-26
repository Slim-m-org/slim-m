// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Theme pictures ready to paint: the bytes for a tile, and the one decoded
/// picture behind the app.
library;

import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' show AppLog, LogTag;
import 'package:slimm_design_system/design_system.dart';

import '../../../providers/bounded_image_decode.dart';
import '../../background/providers/background_image_store.dart';
import '../../background/providers/background_tone.dart';
import '../../background/providers/theme_picture_ref.dart';
import 'official_themes.dart';
import 'theme_store.dart';

/// The longest side a picture is kept at, so memory stays small.
const themePictureMaxSide = 2560;

/// A picture this large is refused before any pixel is allocated.
const themePictureMaxSourcePixels = 100 * 1000 * 1000;

/// Enough of a picture to know how dark and how light it gets.
const _toneSide = 256;

/// A picture's file, and its tonal range, which sets how far it must fade.
class ThemePictureData {
  const ThemePictureData(this.bytes, this.range);

  final Uint8List bytes;
  final PictureRange range;
}

/// How the app paints a picture under [tokens]: as the theme asks, faded at
/// least as far as keeps text readable over it.
AppBackgroundStyle themePictureStyle(
  AppTokens tokens,
  ThemePicture treatment,
  PictureRange range,
) => AppBackgroundStyle(
  dim: effectiveBackgroundDim(tokens, treatment.dim, range),
  vignette: treatment.vignette,
  blur: treatment.blur,
);

typedef _Loaded = ({Uint8List bytes, OfficialPictureInfo? info});

/// The file behind [picture], the [small] one where there is one; null when
/// the picture is gone.
Future<_Loaded?> _load(Ref ref, ThemePictureRef picture, bool small) async {
  final store = ref.read(backgroundImageStoreProvider);
  Uint8List? bytes;
  OfficialPictureInfo? info;
  switch (picture) {
    case OfficialPicture(:final id):
      info = await ref.watch(officialPictureInfoProvider(id).future);
      if (info == null) return null;
      bytes = await loadOfficialPicture(
        ref.read(themeAssetsProvider),
        small ? info.preview : info.file,
      );
    case KeptPicture(:final id):
      bytes = await store.read(id);
    case SpacePicture(:final id):
      bytes =
          await store.read(picture.storeName) ??
          await ref.watch(spaceThemePictureProvider(id).future);
  }
  return bytes == null ? null : (bytes: bytes, info: info);
}

/// What a tile paints. A missing or unreadable picture is null, never an error.
final themePictureProvider = FutureProvider.autoDispose
    .family<ThemePictureData?, ThemePictureRef>((ref, picture) async {
      try {
        final loaded = await _load(ref, picture, true);
        if (loaded == null) return null;
        final (:bytes, :info) = loaded;
        if (info != null) {
          return ThemePictureData(bytes, info.range);
        }
        final image = await decodeBoundedImage(
          bytes,
          maxSide: _toneSide,
          maxSourcePixels: themePictureMaxSourcePixels,
        );
        try {
          final range = await pictureRangeOf(image);
          return range == null ? null : ThemePictureData(bytes, range);
        } finally {
          image.dispose();
        }
      } catch (error, stack) {
        _swallow(error, stack);
        return null;
      }
    });

/// The picture behind the app, decoded once for as long as something shows it.
class AppPicture {
  const AppPicture(this.image, this.range);

  final ui.Image image;
  final PictureRange range;
}

final appPictureProvider = FutureProvider.autoDispose
    .family<AppPicture?, ThemePictureRef>((ref, picture) async {
      ui.Image? image;
      var gone = false;
      ref.onDispose(() {
        gone = true;
        image?.dispose();
      });
      try {
        final loaded = await _load(ref, picture, false);
        if (loaded == null || gone) return null;
        final info = loaded.info;
        final decoded = await decodeBoundedImage(
          loaded.bytes,
          maxSide: themePictureMaxSide,
          maxSourcePixels: themePictureMaxSourcePixels,
        );
        final range = gone
            ? null
            : info?.range ?? await pictureRangeOf(decoded);
        if (gone || range == null) {
          decoded.dispose();
          return null;
        }
        image = decoded;
        return AppPicture(decoded, range);
      } catch (error, stack) {
        _swallow(error, stack);
        return null;
      }
    });

void _swallow(Object error, StackTrace stack) => AppLog.swallowed(
  LogTag.media,
  'Could not show a theme picture',
  error,
  stack,
);

/// [bytes] as the device keeps a picture, or null when it cannot be read.
Future<ThemePictureData?> prepareThemePicture(Uint8List bytes) async {
  final prepared = await prepareBackground(
    bytes,
    maxSide: themePictureMaxSide,
    maxSourcePixels: themePictureMaxSourcePixels,
  );
  return prepared == null
      ? null
      : ThemePictureData(prepared.png, prepared.range);
}

/// The sides tried, largest first, until a picture fits in a theme file.
const _sharedSides = [1920, 1600, 1280, 1024, 800, 640];

/// [bytes] small enough to share or save in a theme file, or null when no
/// size of it fits.
Future<Uint8List?> shareableThemePicture(
  Uint8List bytes, {
  required int maxBytes,
}) async {
  if (bytes.length <= maxBytes) return bytes;
  for (final side in _sharedSides) {
    final smaller = await prepareBackground(
      bytes,
      maxSide: side,
      maxSourcePixels: themePictureMaxSourcePixels,
    );
    if (smaller == null) return null;
    if (smaller.png.length <= maxBytes) return smaller.png;
  }
  return null;
}
