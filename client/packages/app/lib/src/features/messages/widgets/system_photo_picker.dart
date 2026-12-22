// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The Android system photo picker, the one gallery both composer entries open.
///
/// `file_picker`'s media filter lands in the Documents browser on Android
/// (opening in Downloads, not the camera roll), and a photo strip read through
/// `photo_manager` showed a third, differently sorted list. `image_picker`
/// launches the real photo picker, which lists the newest photos first and
/// needs no media permission.
library;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:image_picker/image_picker.dart';
import 'package:image_picker_android/image_picker_android.dart';
import 'package:image_picker_platform_interface/image_picker_platform_interface.dart';

import '../../composer/widgets/photo_name.dart';

export 'picked_copies_none.dart' if (dart.library.io) 'picked_copies_io.dart';

/// Whether this host has it; a provider so tests can pick a platform.
final systemPhotoPickerAvailableProvider = Provider<bool>(
  (ref) => hasSystemPhotoPicker(),
);

/// Opens the photo picker and answers the chosen files, empty if cancelled.
typedef SystemPhotoPicker =
    Future<List<PlatformFile>> Function({
      required bool videos,
      required bool multiple,
    });

/// Only Android has this picker; iOS keeps `PHPicker` through `file_picker`.
bool hasSystemPhotoPicker() =>
    !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

Future<List<PlatformFile>> _pickFromSystem(
  PickedCopyLog log,
  Map<String, int> made, {
  required bool videos,
  required bool multiple,
}) async {
  final platform = ImagePickerPlatform.instance;
  // Off by default, which opens the Documents browser instead of the photo picker.
  if (platform is ImagePickerAndroid) platform.useAndroidPhotoPicker = true;
  final picker = ImagePicker();
  final files = switch ((multiple, videos)) {
    (true, true) => await picker.pickMultipleMedia(requestFullMetadata: false),
    (true, false) => await picker.pickMultiImage(requestFullMetadata: false),
    (false, true) => [?await picker.pickMedia(requestFullMetadata: false)],
    (false, false) => [
      ?await picker.pickImage(
        source: ImageSource.gallery,
        requestFullMetadata: false,
      ),
    ],
  };
  log.record(files.map((f) => f.path));
  final names = libraryNames(
    [for (final f in files) f.name],
    DateTime.now(),
    made,
  );
  return [
    for (var i = 0; i < files.length; i++) _PickedXFile(files[i], names[i]),
  ];
}

const _videoExtensions = {'mp4', 'mov', 'm4v', 'webm', '3gp', 'mkv'};

/// The names [picked] are attached under: the picker's own, unless it is only a media id.
///
/// Two that land on the same name are numbered, so neither tile hides the other;
/// [made] counts the made-up names and is kept from one pick to the next.
@visibleForTesting
List<String> libraryNames(
  List<String> picked,
  DateTime now,
  Map<String, int> made,
) {
  final kept = <String, int>{};
  String numbered(String name) {
    final shown = readablePhotoName(
      title: _mediaId.hasMatch(name) ? null : name,
      cacheName: name,
      taken: now,
      isVideo: _videoExtensions.contains(name.split('.').last.toLowerCase()),
    );
    return _numbered(shown, shown == name ? kept : made);
  }

  return [for (final name in picked) numbered(name)];
}

/// A name of only digits is a media id, however short.
final _mediaId = RegExp(r'^\d+(\.[^.]*)?$');

String _numbered(String name, Map<String, int> seen) {
  final count = seen.update(name, (n) => n + 1, ifAbsent: () => 1);
  if (count == 1) return name;
  final dot = name.lastIndexOf('.');
  final stem = dot > 0 ? name.substring(0, dot) : name;
  final extension = dot > 0 ? name.substring(dot) : '';
  return '$stem $count$extension';
}

/// Injectable because `image_picker` has no implementation under test.
final systemPhotoPickerProvider = Provider<SystemPhotoPicker>((ref) {
  final log = ref.watch(pickedCopyLogProvider);
  final made = <String, int>{};
  return ({required bool videos, required bool multiple}) =>
      _pickFromSystem(log, made, videos: videos, multiple: multiple);
});

/// The paths the photo picker copied, so they can be deleted once unread.
class PickedCopyLog {
  final Set<String> _paths = {};

  void record(Iterable<String> paths) => _paths.addAll(paths);

  /// Hands over every recorded path and forgets them.
  List<String> drain() {
    final taken = _paths.toList();
    _paths.clear();
    return taken;
  }
}

final pickedCopyLogProvider = Provider<PickedCopyLog>((ref) => PickedCopyLog());

final class _PickedXFile extends PlatformFile {
  _PickedXFile(this._file, this.name);

  final XFile _file;

  @override
  final String name;

  @override
  Uri get uri => Uri.file(_file.path);

  @override
  XFile get xFile => _file;

  @override
  int? lengthSync() => null;

  @override
  Future<int?> length() => _file.length();

  @override
  Future<Uint8List> readAsBytes() => _file.readAsBytes();

  @override
  Stream<Uint8List> readAsByteStream() => _file.openRead();
}
