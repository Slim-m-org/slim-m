// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Picking, staging and the actions sheet for one composer.
library;

import 'dart:async';
import 'dart:typed_data';

import 'package:desktop_drop/desktop_drop.dart' show DropItem;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../channels/providers/channel_permissions.dart';
import '../../messages/widgets/attachment_picker.dart';
import '../providers/composer_panel.dart';
import 'composer_gif_command.dart' show ComposerPickerController;
import '../../modules/widgets/app_launcher_sheet.dart';
import 'composer_attachments.dart';
import 'composer_clipboard_paste.dart';
import 'composer_extras.dart';
import 'composer_photo_strip.dart';
import 'gif_picker.dart' as gif;
import 'picker_temp_files.dart';
import 'poll_composer_sheet.dart';

class ComposerAttachmentActions {
  ComposerAttachmentActions({
    required this.ref,
    required this.context,
    required this.focus,
    required this.attachments,
    required this.setError,
    required this.isMounted,
  });

  final WidgetRef ref;
  final BuildContext Function() context;
  final FocusNode focus;

  /// A callback because the staging swaps when the channel does.
  final AttachmentStagingController Function() attachments;
  final void Function(String?) setError;
  final bool Function() isMounted;

  void openActions({
    required String channelId,
    required bool canLaunch,
    required VoidCallback onInsertCode,
    required void Function(String) onCommandError,
  }) {
    final context = this.context();
    final hadKeyboard = focus.hasFocus && !onScreenKeyboardWasHidden(context);
    // Else the closing sheet hands focus back to the field, which undoes Photo library swapping the keyboard for the strip.
    focus.unfocus();
    VoidCallback whenMounted(VoidCallback action) => () {
      if (isMounted()) action();
    };
    VoidCallback keepKeyboard(VoidCallback action) => whenMounted(() {
      if (hadKeyboard) focus.requestFocus();
      action();
    });
    final files = ref.read(mayAttachProvider(channelId));
    unawaited(
      showComposerActionsSheet(
        context,
        onPhotoLibrary: !files
            ? null
            : whenMounted(() {
                if (attachments().refuseIfHeld()) return;
                openPhotoStripOr(
                  context,
                  ref,
                  channelId,
                  fallback: keepKeyboard(
                    () => unawaited(
                      pickAttachment(AttachmentSource.mediaLibrary),
                    ),
                  ),
                );
              }),
        onBrowseFiles: !files
            ? null
            : keepKeyboard(
                () => unawaited(pickAttachment(AttachmentSource.fileBrowser)),
              ),
        canPasteImage: !files
            ? Future.value(false)
            : composerClipboardPasteAvailable(
                platform: Theme.of(context).platform,
              ),
        onPasteImage: keepKeyboard(() {
          final target = attachments();
          unawaited(pasteClipboardImage(target.stage, setError));
        }),
        onPoll: keepKeyboard(() => showPollComposerSheet(context, channelId)),
        onCode: keepKeyboard(onInsertCode),
        // Only when there is something to launch; an empty menu entry would dead-end.
        onApps: !canLaunch
            ? null
            : keepKeyboard(() => launchApps(channelId, onCommandError)),
      ).then((picked) {
        if (!picked && hadKeyboard && isMounted()) focus.requestFocus();
      }),
    );
  }

  void launchApps(String channelId, void Function(String) onError) {
    if (!isMounted()) return;
    unawaited(
      showAppLauncherSheet(context(), ref, channelId, onError: onError),
    );
  }

  /// Focus comes back to the field, so Enter sends the GIF without the mouse.
  Future<void> stageGif(Attachment attachment) async {
    focus.requestFocus();
    await gif.stageGif(
      context: context(),
      ref: ref,
      attachments: attachments(),
      onError: setError,
      attachment: attachment,
    );
    if (isMounted()) focus.requestFocus();
  }

  /// The phone opens its panel; a wide window anchors the picker to the button.
  void openGifSearch(
    String channelId,
    String query,
    ComposerPickerController picker,
  ) {
    if (MediaQuery.sizeOf(context()).width < kCompactWidth) {
      openComposerPanel(
        ref,
        channelId,
        ComposerPanelRequest(ComposerPanel.gif, gifQuery: query),
      );
    } else {
      picker.openGif(query);
    }
  }

  /// The keyboard returns for the staged GIF, so the panel leaves as it fills the space.
  void pickedGif(String channelId, Attachment gif) {
    handComposerPanelToKeyboard(ref, channelId);
    unawaited(stageGif(gif));
  }

  /// Desktop has no photo/files split, so one tap opens the document picker.
  void pickFileFromButton() =>
      unawaited(pickAttachment(AttachmentSource.fileBrowser));

  /// Cleared up front so a successful retry leaves no stale failure on screen.
  Future<void> pickAttachment(AttachmentSource source) {
    setError(null);
    // The staging the pick began in, not whichever one is docked when the picker closes.
    final target = attachments();
    if (target.refuseIfHeld()) return Future.value();
    return runAttachmentPick(
      pick: ref.read(attachmentBatchPickerProvider(source)),
      focus: focus,
      isMounted: isMounted,
      onPickerFailed: () => setError('Could not open the file picker.'),
      stage: target.stageFile,
      tempFiles: ref.read(pickerTempFilesProvider),
      onStageFailed: (name) {
        if (isMounted()) setError('Could not read $name.');
      },
    );
  }

  /// Stages bytes from any source, visible at once while the upload runs in
  /// the background; the one way onto the send path.
  Future<void> stageAttachment(Uint8List bytes, String filename) =>
      attachments().stage(bytes, filename);

  /// A file from a picker or a drop; refused up front when over the limit,
  /// which the staging itself then says.
  Future<void> stageFile(FileSource file) => attachments().stageFile(file);

  /// Pasted files stage under their own names, each through the picker's path.
  void handlePastedFiles(List<DropItem> files) {
    setError(null);
    final target = attachments();
    for (final file in files) {
      unawaited(target.stageFile(dropFileSource(file)));
    }
  }

  /// A pasted image takes the same staging path as a picked file.
  void handlePastedImage(Uint8List bytes, String filename) =>
      unawaited(stageAttachment(bytes, filename));
}
