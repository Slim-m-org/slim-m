// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Pasting into a form that asks for files. Text still goes into the field
/// that has the caret; a picture or a file goes to the first field with room.
library;

import 'dart:async';

import 'package:desktop_drop/desktop_drop.dart' show DropItem;
import 'package:flutter/foundation.dart' show Uint8List;
import 'package:flutter/widgets.dart';

import '../../composer/providers/composer_attachment_drop.dart';
import '../../composer/widgets/composer_attachments.dart';
import '../../composer/widgets/composer_clipboard_image.dart';
import '../../composer/widgets/composer_clipboard_paste.dart';

class BotFormPaste extends StatefulWidget {
  const BotFormPaste({super.key, required this.target, required this.child});

  /// Where the next file goes; null while the form takes none.
  final ComposerAttachmentDropTarget? Function() target;
  final Widget child;

  @override
  State<BotFormPaste> createState() => _BotFormPasteState();
}

class _BotFormPasteState extends State<BotFormPaste> {
  @override
  void initState() {
    super.initState();
    startClipboardFilePaste(_image, _files);
  }

  @override
  void dispose() {
    stopClipboardImagePaste(_image);
    super.dispose();
  }

  void _image(Uint8List bytes, String filename) =>
      unawaited(widget.target()?.stage(bytes, filename));

  void _files(List<DropItem> files) {
    for (final file in files) {
      unawaited(widget.target()?.stageFile(dropFileSource(file)));
    }
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    final target = isClipboardPasteChord(event) ? widget.target() : null;
    if (target != null) {
      unawaited(
        pasteClipboardImageFromKeystroke(
          target.stage,
          target.setError,
          textWins: true,
          stageFile: target.stageFile,
        ),
      );
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) => Focus(
    canRequestFocus: false,
    skipTraversal: true,
    onKeyEvent: _onKey,
    child: widget.child,
  );
}
