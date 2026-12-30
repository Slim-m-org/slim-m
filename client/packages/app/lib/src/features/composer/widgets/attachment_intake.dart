// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The one way files that arrive together get into a staging: in the order
/// they came, each on its own, with one notice for everything that went wrong.
library;

import 'package:desktop_drop/desktop_drop.dart' show DropItem;

import '../../../widgets/dropped_item_kind.dart';
import '../providers/composer_attachment_drop.dart';
import 'attachment_limit.dart';
import 'composer_attachments.dart';

/// [notes] are what the caller already knows was left out.
Future<void> stageAll(
  AttachmentStagingController staging,
  Iterable<FileSource> files, {
  Iterable<String> notes = const [],
}) async {
  staging.dismissRefusal();
  final said = <String>{...notes};
  final oversize = OversizeFiles();
  void tell() {
    final all = [...said, ?oversize.sentence];
    if (all.isNotEmpty) staging.refuse(all.join(' '));
  }

  tell();
  for (final file in files) {
    final refusal = await staging.stageFile(file, oversize: oversize);
    if (refusal != null) said.add(refusal);
    tell();
  }
}

/// [stageAll] for items dropped or pasted, leaving out what is not a file.
Future<void> stageDropped(
  ComposerAttachmentDropTarget target,
  List<DropItem> items, {
  String verb = 'drop',
}) {
  target.setError(null);
  final notes = <String>{};
  final files = <FileSource>[];
  for (final item in items) {
    if (isDroppedFolder(item)) {
      notes.add("Folders can't be attached - $verb a file instead.");
    } else if (isDroppedAddress(item)) {
      notes.add("Only files can be attached - save it first, then $verb it.");
    } else {
      files.add(dropFileSource(item));
    }
  }
  return stageAll(target.staging, files, notes: notes);
}
