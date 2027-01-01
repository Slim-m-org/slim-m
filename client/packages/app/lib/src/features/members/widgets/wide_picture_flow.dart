// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Picking, cropping, uploading and removing one of a profile's two wide
/// pictures, yours or a bot's: the banner and the picture on a call tile. A gif
/// goes up as picked; a still is cropped to the picture's shape first.
library;

import 'dart:typed_data';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' show LogTag, reportFailure;

import '../../../widgets/confirm_dialog.dart';
import '../../../widgets/run_guarded.dart';
import '../../messages/providers/attachment_preview_bytes.dart'
    show looksAnimated;
import '../../messages/widgets/attachment_picker.dart';
import '../../messages/widgets/image_downscale.dart';
import '../../voice/widgets/call_participant_tiles.dart';
import '../../voice/widgets/call_tile_crop_marks.dart';
import '../providers/member_actions.dart';
import '../providers/picture_owner.dart';
import 'avatar_crop_sheet.dart';
import 'profile_banner.dart';

/// The server's cap on a profile picture, less room for the encoder's overhead.
const int _maxBytes = 2 * 1024 * 1024 - 64 * 1024;

const int _maxEdge = 1280;

/// What differs between the two on the way up.
enum WidePicture {
  banner(
    ProfilePicture.banner,
    picking: 'pick a banner photo',
    uploading: 'upload the banner',
    removing: 'remove the banner',
  ),
  callTile(
    ProfilePicture.callTile,
    picking: 'pick a call tile photo',
    uploading: 'upload the call tile picture',
    removing: 'remove the call tile picture',
  );

  const WidePicture(
    this.slot, {
    required this.picking,
    required this.uploading,
    required this.removing,
  });

  final ProfilePicture slot;

  /// What failed, as each step's failure says it.
  final String picking;
  final String uploading;
  final String removing;

  Future<Uint8List?> _crop(
    BuildContext context,
    Uint8List bytes, {
    required bool isBots,
  }) => switch (this) {
    banner => showAvatarCropSheet(
      context,
      bytes,
      circular: false,
      aspect: kProfileBannerCropAspect,
      shownAspect: kProfileBannerAspect,
      title: isBots ? 'Crop the banner' : 'Crop your picture',
    ),
    callTile => showAvatarCropSheet(
      context,
      bytes,
      circular: false,
      aspect: kCallTilePictureAspect,
      shownAspect: kCallTileWidestAspect,
      narrowestShown: kCallTileNarrowestAspect,
      shownHint:
          'A tile may cut off the dimmed edges. The avatar and name sit on top.',
      over: const CallTileCropMarks(),
      title: isBots ? 'Crop the picture' : 'Crop your picture',
    ),
  };

  Future<Object?> _upload(MemberActions to, List<int> bytes, String? botId) =>
      switch (this) {
        banner => to.uploadBanner(bytes, botId: botId),
        callTile => to.uploadCallTilePicture(bytes, botId: botId),
      };

  Future<void> _delete(MemberActions from, String? botId) => switch (this) {
    banner => from.deleteBanner(botId: botId),
    callTile => from.deleteCallTilePicture(botId: botId),
  };
}

mixin WidePictureState<W extends ConsumerStatefulWidget>
    on ConsumerState<W>, GuardedActionState<W> {
  WidePicture get which;

  /// The bot whose picture this is; null is your own.
  String? get botId => null;

  /// Whether a picture is on its way up or being removed, and not yet read back.
  bool pictureBusy = false;

  /// Whether that is one on its way up.
  bool pictureUploading = false;

  Future<void> choosePicture() async {
    clearActionError();
    final bytes = await _pickBytes();
    if (bytes == null || !mounted) return;
    var cropped = bytes;
    if (!looksAnimated(bytes)) {
      final result = await which._crop(context, bytes, isBots: botId != null);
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
      which.uploading,
      () => which._upload(actions, fitted, botId),
      uploading: true,
    );
  }

  Future<void> removePicture() async {
    // A banner can be left unused instead, so only a tile picture is asked about.
    if (which == WidePicture.callTile) {
      final confirmed = await confirmDangerousAction(
        context,
        title: 'Remove the picture?',
        message: 'It is deleted. Tiles using it return to the banner.',
        confirmLabel: 'Remove picture',
      );
      if (!confirmed || !mounted) return;
    }
    final actions = ref.read(memberActionsProvider);
    await _run(which.removing, () => which._delete(actions, botId));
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
      reportFailure(LogTag.media, which.picking, e, stack);
      setActionError('Could not open that photo.');
      return null;
    }
  }

  Future<void> _run(
    String whatFailed,
    Future<Object?> Function() action, {
    bool uploading = false,
  }) async {
    clearActionError();
    setState(() {
      pictureBusy = true;
      pictureUploading = uploading;
    });
    final container = ProviderScope.containerOf(context, listen: false);
    final botId = this.botId;
    final onRow = botId == null
        ? null
        : botPictureErrorProvider((botId: botId, which: which.slot));
    if (onRow != null) container.read(onRow.notifier).state = null;
    var failure = await runGuarded(whatFailed: whatFailed, action: action);
    if (failure == null) {
      final reread = await runGuarded(
        whatFailed: 'show the change, which is saved',
        action: () => refreshPictureOwner(container, botId),
      );
      if (mounted) failure = reread;
    }
    if (mounted) {
      if (failure != null) setActionError(failure);
      setState(() {
        pictureBusy = false;
        pictureUploading = false;
      });
    } else if (onRow != null) {
      // The sheet is gone, so the bot's row says it instead.
      container.read(onRow.notifier).state = failure;
    }
  }
}
