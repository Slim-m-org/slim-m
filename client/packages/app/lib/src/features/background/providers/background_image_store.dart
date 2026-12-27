// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Where theme pictures are kept on this device: files in the application
/// support directory on native, IndexedDB on web.
library;

import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'background_image_store_web.dart'
    if (dart.library.io) 'background_image_store_io.dart';

/// The one picture older versions kept, still under its old name.
const legacyBackgroundName = 'background';

final _safeName = RegExp(r'^[A-Za-z0-9-]{1,80}$');

/// Whether [name] may name a stored picture: part of it can come from a server.
bool isPictureName(String name) => _safeName.hasMatch(name);

/// Encoded pictures by name. Reads and writes never throw: a failure, or a
/// name that is not [isPictureName], reads as no picture.
abstract interface class BackgroundImageStore {
  Future<Uint8List?> read(String name);

  /// Whether [bytes] were kept.
  Future<bool> write(String name, Uint8List bytes);

  Future<void> clear(String name);
}

/// A store that forgets on exit, for tests and for a device that refuses disk.
class MemoryBackgroundImageStore implements BackgroundImageStore {
  final pictures = <String, Uint8List>{};

  @override
  Future<Uint8List?> read(String name) async => pictures[name];

  @override
  Future<bool> write(String name, Uint8List bytes) async {
    if (!isPictureName(name)) return false;
    pictures[name] = bytes;
    return true;
  }

  @override
  Future<void> clear(String name) async => pictures.remove(name);
}

final backgroundImageStoreProvider = Provider<BackgroundImageStore>(
  (ref) => createBackgroundImageStore(),
);
