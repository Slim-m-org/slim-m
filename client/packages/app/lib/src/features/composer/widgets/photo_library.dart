// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The seam between the composer's photo strip and the device photo library.
///
/// `photo_manager` is native-only, so the strip talks to this interface and the
/// plugin sits behind a conditional import: web gets no library at all rather
/// than a stub that fails when called.
library;

import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'photo_library_none.dart'
    if (dart.library.io) 'photo_library_native.dart';
import 'staged_attachment_model.dart';

/// How much of the library the OS let the app read.
enum PhotoAccess {
  /// Every photo.
  full,

  /// Only the photos the user picked (iOS 14+, Android 14+).
  limited,

  /// Nothing; the strip falls back to the system picker.
  denied,
}

/// One recent photo; its bytes load on demand.
class RecentPhoto {
  const RecentPhoto(this.id, {this.isVideo = false, this.bytes, this.duration});
  final String id;

  /// The original's size when the library can tell it without downloading; read for videos only.
  final int? bytes;

  /// A video's length, shown on its badge when the library reports it.
  final Duration? duration;

  /// A video shows a badge on its tile and attaches like any other file.
  final bool isVideo;
}

abstract interface class PhotoLibrary {
  Future<PhotoAccess> requestAccess();

  Future<List<RecentPhoto>> recent(int count);

  Future<Uint8List?> thumbnail(String id, int pixels);

  /// The original, read only when staged so a large one streams.
  Future<FileSource?> original(String id);

  /// Deletes the cached copies [original] made.
  Future<void> clearCache();

  /// Reopens the OS selection UI so a limited grant can be widened.
  Future<void> manageLimited();
}

/// Null wherever the device has no photo library to read (web, desktop), which
/// is a capability check and never a layout decision.
final photoLibraryProvider = Provider<PhotoLibrary?>(
  (ref) => createPhotoLibrary(),
);
