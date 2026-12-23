// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The files a bot's form asks for: picked, dropped or pasted, uploaded at
/// once, and given to the bot alone when the form is sent.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart';

import '../../../widgets/app_drop_zone.dart';
import '../../../widgets/labeled_field.dart';
import '../../channels/widgets/channel_attachment_drop_zone.dart';
import '../../composer/providers/composer_attachment_drop.dart';
import '../../composer/widgets/composer_attachments.dart';
import '../../composer/widgets/staged_attachment_tile.dart';
import 'attachment_picker.dart';
import 'bot_form_answers.dart';
import 'bot_form_labels.dart';

/// Where a dropped or pasted file goes; a field for one file swaps it.
ComposerAttachmentDropTarget botFormFileTarget(
  api.BotFormField field,
  AttachmentStagingController files,
) {
  void makeRoom() {
    if (field.maxValues == 1 && files.isFull) {
      files.remove(files.items.single.localId);
    }
  }

  return ComposerAttachmentDropTarget(
    stage: (bytes, filename) async {
      makeRoom();
      await files.stage(bytes, filename);
    },
    stageFile: (file) async {
      makeRoom();
      await files.stageFile(file);
    },
    setError: (message) =>
        message == null ? files.dismissRefusal() : files.refuse(message),
  );
}

class BotFormFilesField extends ConsumerStatefulWidget {
  const BotFormFilesField({
    super.key,
    required this.field,
    required this.files,
    required this.botName,
    required this.enabled,
  });

  final api.BotFormField field;
  final AttachmentStagingController files;

  /// Who gets the files, as the form names the bot.
  final String botName;
  final bool enabled;

  @override
  ConsumerState<BotFormFilesField> createState() => _BotFormFilesFieldState();
}

class _BotFormFilesFieldState extends ConsumerState<BotFormFilesField> {
  final _button = FocusNode(debugLabel: 'form files');

  ComposerAttachmentDropTarget get _target =>
      botFormFileTarget(widget.field, widget.files);

  @override
  void dispose() {
    _button.dispose();
    super.dispose();
  }

  Future<void> _pick(AttachmentSource source) {
    final target = _target..setError(null);
    return runAttachmentPick(
      pick: ref.read(attachmentBatchPickerProvider(source)),
      focus: _button,
      isMounted: () => mounted,
      onPickerFailed: () => target.setError('Could not open the file picker.'),
      stage: target.stageFile,
    );
  }

  @override
  Widget build(BuildContext context) {
    final files = widget.files;
    return ListenableBuilder(
      listenable: files,
      builder: (context, _) => LabeledField(
        label: botFieldLabel(widget.field),
        description: botFieldHelper(widget.field),
        child: AppDropZone(
          enabled: widget.enabled,
          label: 'Drop to add',
          icon: AppIcons.attachFile,
          onDrop: (dropped, _) =>
              unawaited(handleComposerDrop(dropped, _target)),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: AppSpacing.s8,
            children: [
              _receiver(context),
              for (final file in files.items) ..._row(context, file),
              if (files.refusal case final refusal?)
                AppErrorState(
                  message: refusal,
                  onDismiss: files.dismissRefusal,
                ),
              if (!files.isFull || widget.field.maxValues == 1) _buttons(),
            ],
          ),
        ),
      ),
    );
  }

  /// Said before anything is picked: a file cannot be taken back from a bot.
  Widget _receiver(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: AppSpacing.s8,
      children: [
        Icon(AppIcons.info, size: AppSizes.icon16, color: tokens.textSecondary),
        Expanded(
          child: Text(
            'Files you add go to ${widget.botName} when you send the form. '
            'It can download and keep them.',
            style: AppText.caption.copyWith(color: tokens.textPrimary),
          ),
        ),
      ],
    );
  }

  List<Widget> _row(BuildContext context, StagedAttachment file) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final files = widget.files;
    return [
      IgnorePointer(
        ignoring: !widget.enabled,
        child: StagedAttachmentTile(
          key: ValueKey(file.localId),
          attachment: file,
          showSize: true,
          onRemove: () => files.remove(file.localId),
          onRetry: () => files.retry(file.localId),
        ),
      ),
      if (refusedFile(widget.field, file) case final said?)
        Semantics(
          liveRegion: true,
          child: Text(
            said,
            style: AppText.caption.copyWith(color: tokens.dangerText),
          ),
        ),
    ];
  }

  /// A phone's photos and files are two pickers; everywhere else one has both.
  Widget _buttons() {
    final more = widget.files.isEmpty ? 'Choose' : 'Choose other';
    final one = widget.field.maxValues == 1;
    final word = one ? 'file' : 'files';
    Widget button(
      String label,
      IconData icon,
      AttachmentSource source, {
      FocusNode? focus,
    }) => AppButton(
      label: label,
      icon: icon,
      focusNode: focus,
      disabled: !widget.enabled,
      onPressed: () => unawaited(_pick(source)),
    );
    return Wrap(
      spacing: AppSpacing.s8,
      runSpacing: AppSpacing.s8,
      children: [
        if (!dropZoneSupported())
          button('Photos', AppIcons.image, AttachmentSource.mediaLibrary),
        button(
          dropZoneSupported() ? (one ? '$more $word' : 'Add $word') : 'Files',
          AppIcons.attachFile,
          AttachmentSource.fileBrowser,
          focus: _button,
        ),
      ],
    );
  }
}
