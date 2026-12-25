// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Small pictures of the screens and windows a source picker lists.
library;

import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show ValueNotifier;
import 'package:flutter_webrtc/flutter_webrtc.dart' as webrtc;

/// JPEG pictures by source id, filled in as the plugin takes them; only X11 sends any.
final shareSourcePictures = ValueNotifier<Map<String, Uint8List>>(const {});

StreamSubscription<webrtc.DesktopCapturerSource>? _taken;

/// Starts collecting for the list about to be asked for.
void collectShareSourcePictures() {
  dropShareSourcePictures();
  _taken = webrtc.desktopCapturer.onThumbnailChanged.stream.listen((source) {
    final picture = source.thumbnail;
    if (picture == null || picture.isEmpty) return;
    shareSourcePictures.value = {
      ...shareSourcePictures.value,
      source.id: picture,
    };
  });
}

/// Lets go of every picture once the picker is closed: they are full size.
void dropShareSourcePictures() {
  unawaited(_taken?.cancel());
  _taken = null;
  shareSourcePictures.value = const {};
}
