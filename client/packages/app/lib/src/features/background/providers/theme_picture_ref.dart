// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Which picture a theme brings: one kept on this device, one the Space
/// stores, or one that ships with the app.
library;

import 'package:flutter/foundation.dart';

@immutable
sealed class ThemePictureRef {
  const ThemePictureRef(this.id);

  final String id;

  /// How it is stored beside a theme: `kept:<name>`, `space:<id>` or `official:<id>`.
  String get key;

  static ThemePictureRef? parse(Object? key) {
    if (key is! String) return null;
    final colon = key.indexOf(':');
    if (colon < 0 || colon == key.length - 1) return null;
    final id = key.substring(colon + 1);
    return switch (key.substring(0, colon)) {
      'kept' => KeptPicture(id),
      'space' => SpacePicture(id),
      'official' => OfficialPicture(id),
      _ => null,
    };
  }

  /// The name its bytes have in the device's store; null for one that ships.
  String? get storeName;

  @override
  bool operator ==(Object other) =>
      other is ThemePictureRef && other.key == key;

  @override
  int get hashCode => key.hashCode;

  @override
  String toString() => key;
}

/// A picture somebody chose here, under its own name in the device's store.
final class KeptPicture extends ThemePictureRef {
  const KeptPicture(super.id);

  @override
  String get key => 'kept:$id';

  @override
  String get storeName => id;
}

/// A Space theme's picture: fetched, and kept here once its theme is used.
final class SpacePicture extends ThemePictureRef {
  const SpacePicture(super.id);

  @override
  String get key => 'space:$id';

  @override
  String get storeName => 'space-$id';
}

final class OfficialPicture extends ThemePictureRef {
  const OfficialPicture(super.id);

  @override
  String get key => 'official:$id';

  @override
  String? get storeName => null;
}
