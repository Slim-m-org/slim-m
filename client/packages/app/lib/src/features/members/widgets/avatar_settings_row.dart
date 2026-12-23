// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The picture row, yours or a bot's: the current picture and a Change menu,
/// with the whole of [around] taking a dropped image.
///
/// The menu is `showAvatarPhotoMenu`: take, choose, browse, remove. Choose
/// and browse stay two rows because a Photos-only pick cannot reach a picture
/// that arrived by download or AirDrop. See `attachment_picker.dart`.
library;

import 'dart:async';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' show LogTag, reportFailure;
import 'package:slimm_design_system/design_system.dart';

import '../../../widgets/run_guarded.dart';
import '../../messages/widgets/attachment_picker.dart';
import '../../messages/widgets/image_downscale.dart'
    show canDecodeImage, unreadableImageMessage;
import '../../messages/widgets/image_drop_zone.dart';
import '../../settings/widgets/settings_section_header.dart';
import '../providers/member_actions.dart';
import '../providers/picture_owner.dart';
import 'avatar_crop_sheet.dart';
import 'avatar_photo_menu.dart';
import 'identity_row.dart';
import 'user_avatar.dart';

const double _avatarSize = AppAvatarSize.s40;

class AvatarSettingsRow extends ConsumerStatefulWidget {
  const AvatarSettingsRow({super.key, this.botId, required this.around});

  /// The bot whose picture this is; null is your own.
  final String? botId;

  /// The card the row sits in, built around it.
  final Widget Function(Widget row) around;

  @override
  ConsumerState<AvatarSettingsRow> createState() => _AvatarSettingsRowState();
}

class _AvatarSettingsRowState extends ConsumerState<AvatarSettingsRow>
    with GuardedActionState<AvatarSettingsRow> {
  bool _busy = false;

  /// Fires the same tick every other tappable in this system does, since a
  /// plain [InkWell] carries none of that on its own.
  void _onTapChange(bool hasAvatar, BuildContext button) {
    AppHaptics.selection();
    unawaited(_openMenu(hasAvatar, button));
  }

  Future<void> _openMenu(bool hasAvatar, BuildContext button) async {
    final action = await showAvatarPhotoMenu(
      button,
      canTake: ref.read(avatarCameraCaptureProvider) != null,
      canRemove: hasAvatar,
    );
    if (action == null || !mounted) return;
    // Cleared up front, same precedent as composer.dart's own _pickAttachment: a retry must not keep showing an earlier failure.
    clearActionError();
    switch (action) {
      case AvatarPhotoAction.remove:
        await _remove();
      case AvatarPhotoAction.take:
        await _take();
      case AvatarPhotoAction.choose:
        await _pickFile(AttachmentSource.photoLibrary);
      case AvatarPhotoAction.browse:
        await _pickFile(AttachmentSource.stillImageFiles);
    }
  }

  Future<void> _take() async {
    final Uint8List? shot;
    try {
      shot = await ref.read(avatarCameraCaptureProvider)!();
    } catch (e, stack) {
      reportFailure(LogTag.media, 'take an avatar photo', e, stack);
      setActionError('Could not open the camera.');
      return;
    }
    await _crop(shot);
  }

  Future<void> _pickFile(AttachmentSource source) async {
    final PlatformFile? file;
    try {
      file = await ref.read(attachmentPickerProvider(source))();
    } catch (e, stack) {
      reportFailure(LogTag.media, 'pick an avatar file', e, stack);
      setActionError('Could not open the file picker.');
      return;
    }
    if (file == null) return;
    final Uint8List bytes;
    try {
      // readAsBytes streams from disk, since eager loading OOMs on a large pick.
      bytes = await file.readAsBytes();
    } catch (e, stack) {
      reportFailure(LogTag.media, 'read an avatar file', e, stack);
      setActionError('Could not open that photo.');
      return;
    }
    await _crop(bytes);
  }

  Future<void> _crop(Uint8List? picked) async {
    if (picked == null || !mounted) return;
    if (!await canDecodeImage(picked)) {
      setActionError(unreadableImageMessage);
      return;
    }
    if (!mounted) return;

    // Cropped before upload: a phone photo is routinely past the server's 2 MB cap.
    final bytes = await showAvatarCropSheet(
      context,
      picked,
      title: widget.botId == null ? 'Crop your picture' : 'Crop the picture',
    );
    if (bytes == null || !mounted) return;

    final actions = ref.read(memberActionsProvider);
    await _run(
      'upload the picture',
      () => actions.uploadAvatar(bytes, botId: widget.botId),
    );
  }

  Future<void> _remove() async {
    final actions = ref.read(memberActionsProvider);
    await _run(
      'remove the picture',
      () => actions.deleteAvatar(botId: widget.botId),
    );
  }

  Future<void> _run(
    String whatFailed,
    Future<Object?> Function() action,
  ) async {
    setState(() => _busy = true);
    final container = ProviderScope.containerOf(context, listen: false);
    final botId = widget.botId;
    final onRow = botId == null
        ? null
        : botPictureErrorProvider((botId: botId, banner: false));
    if (onRow != null) container.read(onRow.notifier).state = null;
    final failure = await runGuarded(whatFailed: whatFailed, action: action);
    if (failure == null) refreshPictureOwner(container, botId);
    if (mounted) {
      if (failure != null) setActionError(failure);
      setState(() => _busy = false);
    } else if (onRow != null) {
      // The sheet is gone, so the bot's row says it instead.
      container.read(onRow.notifier).state = failure;
    }
  }

  @override
  Widget build(BuildContext context) {
    final owner = ref.watch(pictureOwnerProvider(widget.botId));
    final hasAvatar = owner?.avatarUpdatedAt != null;
    final enabled = owner != null && !_busy;

    return ImageDropZone(
      enabled: enabled,
      label: widget.botId == null
          ? 'Drop to set your picture'
          : 'Drop to set its picture',
      onImage: (bytes, _) => unawaited(_crop(bytes)),
      onRejected: setActionError,
      child: widget.around(
        Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            IdentityRow(
              leading: ExcludeSemantics(
                child: Stack(
                  alignment: Alignment.center,
                  children: [
                    UserAvatar(
                      userId: owner?.id,
                      name: owner?.displayName ?? '',
                      size: _avatarSize,
                    ),
                    if (_busy) const AppSpinner(size: AppSpinnerSize.md),
                  ],
                ),
              ),
              title: 'Picture',
              caption: 'Square images work best.',
              trailing: [
                Builder(
                  builder: (button) => AppButton(
                    label: 'Change',
                    semanticLabel: widget.botId == null
                        ? 'Change profile picture'
                        : "Change ${owner?.displayName ?? 'bot'}'s picture",
                    onPressed: enabled
                        ? () => _onTapChange(hasAvatar, button)
                        : null,
                  ),
                ),
              ],
            ),
            if (actionError != null)
              SettingsCardBlock(
                children: [
                  AppErrorState(
                    message: actionError!,
                    onDismiss: clearActionError,
                  ),
                ],
              ),
          ],
        ),
      ),
    );
  }
}
