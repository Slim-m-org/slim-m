// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The banner row, yours or a bot's: add, change or remove the image. With no
/// image the band follows the profile colour, which has its own row. A gif goes up
/// as picked; a still is cropped to the banner shape first.
library;

import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' show LogTag, reportFailure;
import 'package:slimm_design_system/design_system.dart';

import '../../../widgets/run_guarded.dart';
import '../../messages/providers/attachment_preview_bytes.dart'
    show looksAnimated;
import '../../messages/widgets/attachment_picker.dart';
import '../../messages/widgets/image_downscale.dart';
import 'avatar_crop_sheet.dart';
import 'identity_row.dart';
import 'profile_banner.dart';
import '../providers/member_actions.dart';
import '../providers/picture_owner.dart';

/// The server's cap on a profile picture, less room for the encoder's overhead.
const int _maxBytes = 2 * 1024 * 1024 - 64 * 1024;

const int _maxEdge = 1280;

class BannerSettingsRow extends ConsumerStatefulWidget {
  const BannerSettingsRow({super.key, this.botId});

  /// The bot whose banner this is; null is your own.
  final String? botId;

  @override
  ConsumerState<BannerSettingsRow> createState() => _BannerSettingsRowState();
}

class _BannerSettingsRowState extends ConsumerState<BannerSettingsRow>
    with GuardedActionState<BannerSettingsRow> {
  bool _busy = false;

  Future<void> _choose() async {
    clearActionError();
    final bytes = await _pickBytes();
    if (bytes == null || !mounted) return;
    var cropped = bytes;
    if (!looksAnimated(bytes)) {
      final result = await showAvatarCropSheet(
        context,
        bytes,
        circular: false,
        aspect: kProfileBannerCropAspect,
        shownAspect: kProfileBannerAspect,
        title: widget.botId == null ? 'Crop your picture' : 'Crop the banner',
      );
      if (result == null || !mounted) return;
      cropped = result;
    }
    final fitted = await downscaledToFit(
      cropped,
      maxEdge: _maxEdge,
      maxBytes: _maxBytes,
    );
    if (!mounted) return;
    final actions = ref.read(memberActionsProvider);
    await _run(
      'upload the banner',
      () => actions.uploadBanner(fitted, botId: widget.botId),
    );
  }

  /// The picked photo's bytes, or null after a cancel or a failure that has been shown.
  Future<Uint8List?> _pickBytes() async {
    try {
      final file = await ref.read(
        attachmentPickerProvider(AttachmentSource.photoLibrary),
      )();
      if (file == null) return null;
      final bytes = await file.readAsBytes();
      if (!mounted) return null;
      if (!await canDecodeImage(bytes)) {
        setActionError(unreadableImageMessage);
        return null;
      }
      return bytes;
    } catch (e, stack) {
      reportFailure(LogTag.media, 'pick a banner photo', e, stack);
      setActionError('Could not open that photo.');
      return null;
    }
  }

  Future<void> _run(
    String whatFailed,
    Future<Object?> Function() action,
  ) async {
    clearActionError();
    setState(() => _busy = true);
    final container = ProviderScope.containerOf(context, listen: false);
    final botId = widget.botId;
    final onRow = botId == null
        ? null
        : botPictureErrorProvider((botId: botId, banner: true));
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
    final isSet = owner?.bannerUpdatedAt != null;
    final enabled = owner != null && !_busy;
    final whose = widget.botId == null
        ? 'profile'
        : "${owner?.displayName ?? 'bot'}'s";
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        IdentityRow(
          title: isSet
              ? 'Image'
              : widget.botId == null
              ? 'Follows profile colour'
              : 'None',
          caption: 'Banner',
          trailing: [
            if (isSet)
              AppButton(
                key: const Key('banner-remove'),
                label: 'Remove',
                semanticLabel: 'Remove $whose banner',
                onPressed: enabled
                    ? () => unawaited(
                        _run(
                          'remove the banner',
                          () => ref
                              .read(memberActionsProvider)
                              .deleteBanner(botId: widget.botId),
                        ),
                      )
                    : null,
              ),
            AppButton(
              key: const Key('banner-image-button'),
              label: isSet ? 'Change' : 'Add image',
              semanticLabel: isSet
                  ? 'Change $whose banner image'
                  : 'Add $whose banner image',
              onPressed: enabled ? () => unawaited(_choose()) : null,
            ),
          ],
        ),
        if (actionError != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(
              AppSpacing.s16,
              0,
              AppSpacing.s16,
              AppSpacing.s8,
            ),
            child: AppErrorState(
              message: actionError!,
              onDismiss: clearActionError,
            ),
          ),
      ],
    );
  }
}
