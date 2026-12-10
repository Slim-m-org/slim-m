// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Choosing the audio file a soundboard clip is made from.
library;

import 'package:desktop_drop/desktop_drop.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' show SoundClip;

import '../../../../format.dart';
import '../../../../hidden_characters.dart';
import '../../../../picker_defaults.dart';
import '../../../../picker_extensions.dart';
import '../../../../widgets/dropped_item_kind.dart';

/// Largest clip the server accepts, so a bigger file is refused before it is sent.
const soundClipMaxBytes = 512 * 1024;

/// The longest name a clip may have, mirrored from the server.
const soundClipMaxNameChars = 32;

/// One chosen file, before it is uploaded.
class SoundClipPick {
  const SoundClipPick({required this.fileName, required this.bytes, int? size})
    : _size = size;
  final String fileName;
  final List<int> bytes;

  /// The file's own size, known before its [bytes] are read, so a file too
  /// large to read still says how large it is.
  int get size => _size ?? bytes.length;
  final int? _size;

  /// Over [soundClipMaxBytes], so its [bytes] were never read.
  bool get tooLarge => size > soundClipMaxBytes;

  /// The file's name without its extension, cut to what a clip may be called.
  String get suggestedName {
    final dot = fileName.lastIndexOf('.');
    final stem = (dot > 0 ? fileName.substring(0, dot) : fileName).trim();
    return String.fromCharCodes(stem.runes.take(soundClipMaxNameChars));
  }
}

/// The type a player needs for [fileName], one of the two a clip may be.
String soundClipMimeType(String fileName) =>
    fileName.toLowerCase().endsWith('.wav') ? 'audio/wav' : 'audio/mpeg';

bool _isClipType(String fileName) {
  final name = fileName.toLowerCase();
  return name.endsWith('.mp3') || name.endsWith('.wav');
}

/// Why [pick] cannot become a clip whatever it is named, or null.
String? soundClipFileProblem(SoundClipPick pick) {
  if (!_isClipType(pick.fileName)) {
    return 'Only mp3 and wav files can be clips.';
  }
  if (pick.tooLarge) {
    return 'That file is ${formatByteSize(pick.size)}. A clip can be at most '
        '512 KB.';
  }
  if (pick.size == 0) return 'That file is empty.';
  return null;
}

/// Why [name] cannot be used next to [clips], or null; [renaming] is the clip whose own name it may keep.
String? soundClipNameProblem(
  String name,
  List<SoundClip> clips, {
  String? renaming,
}) {
  if (name.runes.any(isHiddenCharacter)) {
    return 'Names cannot hold hidden characters.';
  }
  final folded = _foldAscii(name);
  final taken = clips.any(
    (c) => c.id != renaming && _foldAscii(c.name) == folded,
  );
  return taken ? 'A clip already has that name.' : null;
}

// The server compares names with SQLite's NOCASE, which folds ASCII letters only.
String _foldAscii(String s) => String.fromCharCodes([
  for (final c in s.codeUnits) c >= 0x41 && c <= 0x5A ? c + 0x20 : c,
]);

/// The first of [items] that is a file; null for a folder alone.
Future<SoundClipPick?> readDroppedSoundClip(List<DropItem> items) async {
  for (final item in items) {
    if (isDroppedFolder(item)) continue;
    return _readPick(item.name, item.length, item.readAsBytes);
  }
  return null;
}

/// Reads the file only once its name and size could make a clip, so a
/// stray multi-gigabyte drop is refused without being loaded.
Future<SoundClipPick> _readPick(
  String fileName,
  Future<int?> Function() length,
  Future<List<int>> Function() read,
) async {
  if (!_isClipType(fileName)) {
    return SoundClipPick(fileName: fileName, bytes: const []);
  }
  final size = await length();
  final sized = SoundClipPick(fileName: fileName, bytes: const [], size: size);
  if (size != null && soundClipFileProblem(sized) != null) return sized;
  return SoundClipPick(fileName: fileName, bytes: await read());
}

/// Picks one mp3 or wav file; null when nothing was chosen.
typedef SoundClipPicker = Future<SoundClipPick?> Function();

/// Injectable because `file_picker` has no platform implementation under test.
final soundClipPickerProvider = Provider<SoundClipPicker>((ref) => _pick);

Future<SoundClipPick?> _pick() async {
  final files = await pickFilesFromStartFolder(
    (start) => FilePicker.pickFiles(
      dialogTitle: 'Choose a sound',
      initialDirectory: start,
      type: FileType.custom,
      allowedExtensions: pickerExtensions(const ['mp3', 'wav']),
    ),
  );
  if (files.isEmpty) return null;
  final file = files.first;
  return _readPick(file.name, file.length, file.readAsBytes);
}
