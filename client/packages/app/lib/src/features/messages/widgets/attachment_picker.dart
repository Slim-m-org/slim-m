// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The two native pickers an attachment action can open, and the seam that
/// makes the choice between them testable.
///
/// `file_picker`'s `type:` decides which OS picker a request opens, and the
/// two do not reach the same files. On iOS `FileType.image` opens the
/// Photos-backed `PHPickerViewController`, which cannot see a file that
/// arrived by download, Files, or a messaging app; no filter opens
/// `UIDocumentPickerViewController` instead, which reaches those but not the
/// camera roll. `emoji_upload_card.dart`'s `_pickImageBytes` documented this
/// first; the composer calling `pickFiles()` with no `type:` at all (so it
/// only ever opened the document picker) was the second time it bit, and the
/// reason a phone could never attach a photo straight from the camera roll.
/// Desktop has no such split, one dialog reaches everything, so a desktop
/// caller uses [AttachmentSource.fileBrowser] directly instead of offering a
/// choice with only one real answer.
library;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../composer/widgets/composer_attachments.dart';
import '../../composer/widgets/picker_temp_files.dart';
import 'package:slimm_api/api.dart' show LogTag, reportFailure;
import '../../../picker_defaults.dart';
import '../../../picker_extensions.dart';
import 'system_photo_picker.dart';

/// Which native picker a request should open.
enum AttachmentSource {
  /// Photos-backed: `PHPickerViewController` on iOS, the media-only picker
  /// on Android.
  photoLibrary,

  /// [photoLibrary] with videos too, for a message attachment.
  mediaLibrary,

  /// The general document browser: `UIDocumentPickerViewController` on iOS,
  /// the SAF browser on Android, the one dialog every desktop platform has.
  fileBrowser,

  /// The same browser limited to still pictures, for a profile picture or
  /// another surface that only takes one.
  stillImageFiles,
}

/// Runs one pick and answers what was chosen, or null if nothing was.
typedef AttachmentPicker = Future<PlatformFile?> Function();

/// Runs one pick that may choose several files, empty if nothing was.
typedef AttachmentBatchPicker = Future<List<PlatformFile>> Function();

/// Android sends both photo sources to the system photo picker, because
/// `file_picker` opens its Documents browser there instead of the camera roll.
bool _isPhotoSource(AttachmentSource source) =>
    source == AttachmentSource.photoLibrary ||
    source == AttachmentSource.mediaLibrary;

/// A compatible representation, so iOS hands over a JPEG rather than the
/// HEIC original that only Apple devices can show; a live photo picked here
/// arrived as HEIC and played as a broken video for everyone else.
Future<PlatformFile?> _pickPhotoLibrary() => pickFromStartFolder(
  (start) => FilePicker.pickFile(
    dialogTitle: 'Choose a photo',
    initialDirectory: start,
    type: FileType.image,
    darwinOptions: const DarwinOptions(
      assetRepresentationMode: DarwinAssetRepresentationMode.compatible,
    ),
  ),
);

/// Every picture and video type a message takes, for a picker that filters by extension.
const mediaExtensions = [
  'png',
  'jpg',
  'jpeg',
  'gif',
  'webp',
  'heic',
  'heif',
  ...videoFileExtensions,
];

/// The filter for a photo-or-video pick.
///
/// `file_picker_web` turns `FileType.media` into `accept="video/*|image/*"`,
/// which is not a valid list (tokens are comma separated), so the browser
/// drops the filter or shows only photos; web names the extensions instead.
({FileType type, List<String>? extensions}) mediaPickFilter({
  required bool web,
}) => web
    ? (type: FileType.custom, extensions: mediaExtensions)
    : (type: FileType.media, extensions: null);

Future<PlatformFile?> _pickMediaLibrary() {
  final filter = mediaPickFilter(web: kIsWeb);
  return pickFromStartFolder(
    (start) => FilePicker.pickFile(
      dialogTitle: 'Choose a photo or video',
      initialDirectory: start,
      type: filter.type,
      allowedExtensions: filter.extensions,
      darwinOptions: const DarwinOptions(
        assetRepresentationMode: DarwinAssetRepresentationMode.compatible,
      ),
    ),
  );
}

Future<PlatformFile?> _pickFileBrowser() => pickFromStartFolder(
  (start) => FilePicker.pickFile(
    dialogTitle: 'Choose a file',
    initialDirectory: start,
  ),
);

/// The picture types every surface accepts as a still image.
const stillImageExtensions = ['png', 'jpg', 'jpeg', 'webp'];

Future<PlatformFile?> _pickStillImageFile() => pickFromStartFolder(
  (start) => FilePicker.pickFile(
    dialogTitle: 'Choose a picture',
    initialDirectory: start,
    type: FileType.custom,
    allowedExtensions: pickerExtensions(stillImageExtensions),
  ),
);

/// The picker each [AttachmentSource] runs, injectable because `file_picker`
/// has no platform implementation under test: without this seam a widget
/// test can tap a picker action and never get past it, the same gap
/// `emojiImagePickerProvider` closes for the emoji upload card.
final attachmentPickerProvider =
    Provider.family<AttachmentPicker, AttachmentSource>((ref, source) {
      if (ref.watch(systemPhotoPickerAvailableProvider) &&
          _isPhotoSource(source)) {
        final pick = ref.watch(systemPhotoPickerProvider);
        return () async {
          final files = await pick(
            videos: source == AttachmentSource.mediaLibrary,
            multiple: false,
          );
          return files.isEmpty ? null : files.first;
        };
      }
      return switch (source) {
        AttachmentSource.photoLibrary => _pickPhotoLibrary,
        AttachmentSource.mediaLibrary => _pickMediaLibrary,
        AttachmentSource.fileBrowser => _pickFileBrowser,
        AttachmentSource.stillImageFiles => _pickStillImageFile,
      };
    });

/// [attachmentPickerProvider], but the Android photo picker may choose several
/// photos at once; every other route picks one file, as it always did.
final attachmentBatchPickerProvider =
    Provider.family<AttachmentBatchPicker, AttachmentSource>((ref, source) {
      if (ref.watch(systemPhotoPickerAvailableProvider) &&
          _isPhotoSource(source)) {
        final pick = ref.watch(systemPhotoPickerProvider);
        return () => pick(
          videos: source == AttachmentSource.mediaLibrary,
          multiple: true,
        );
      }
      final single = ref.watch(attachmentPickerProvider(source));
      return () async => [?await single()];
    });

/// Runs [pick], stages whatever it returns, and re-focuses [focus] on every
/// exit including a cancelled or failed pick - the native picker takes focus
/// with it, and without this the caret never comes back and typing goes
/// nowhere.
///
/// [isMounted] is read after every await, since the widget that started this
/// can be gone by the time either the picker or the stage resolves. Split out
/// of `composer.dart`, which had no line budget left for it.
Future<void> runAttachmentPick({
  required AttachmentBatchPicker pick,
  required FocusNode focus,
  required bool Function() isMounted,
  required VoidCallback onPickerFailed,
  required Future<void> Function(FileSource file) stage,
  PickerTempFiles? tempFiles,
  void Function(String name)? onStageFailed,
}) async {
  final List<PlatformFile> files;
  try {
    files = await pick();
  } catch (e, stack) {
    reportFailure(LogTag.media, 'pick an attachment', e, stack);
    if (!isMounted()) return;
    focus.requestFocus();
    onPickerFailed();
    return;
  }
  // Staging outlives the composer, so a pick made before leaving still lands.
  if (isMounted()) focus.requestFocus();
  // One hold for the whole batch: a refused file must not clear its siblings' copies.
  final batch = Object();
  tempFiles?.update(batch, reading: true);
  try {
    for (final picked in files) {
      try {
        await stage(
          FileSource(
            name: picked.name,
            length: () async => await picked.length() ?? 0,
            readAll: picked.readAsBytes,
            openRead: picked.readAsByteStream,
          ),
        );
      } catch (e, stack) {
        reportFailure(LogTag.media, 'stage a picked file', e, stack);
        onStageFailed?.call(picked.name);
      }
    }
  } finally {
    tempFiles?.update(batch, reading: false);
  }
}
