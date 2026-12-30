// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// From a choice in `showAvatarPhotoMenu` to a cropped picture, for a person's
/// avatar and a webhook's alike.
library;

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' show LogTag, reportFailure;

import '../../messages/widgets/attachment_picker.dart';
import '../../messages/widgets/image_downscale.dart'
    show canDecodeImage, unreadableImageMessage;
import 'avatar_crop_sheet.dart';
import 'avatar_photo_menu.dart';

/// Null when the person backed out, or once [onError] has said what failed.
Future<Uint8List?> pickAvatar(
  BuildContext context,
  AvatarPhotoAction action, {
  required ValueChanged<String> onError,
  String title = 'Crop your picture',
  bool circular = true,
}) async {
  final container = ProviderScope.containerOf(context, listen: false);
  final picked = switch (action) {
    AvatarPhotoAction.take => await _taken(container, onError),
    AvatarPhotoAction.choose => await _file(
      container,
      AttachmentSource.photoLibrary,
      onError,
    ),
    AvatarPhotoAction.browse => await _file(
      container,
      AttachmentSource.stillImageFiles,
      onError,
    ),
    AvatarPhotoAction.remove => null,
  };
  if (picked == null || !context.mounted) return null;
  return croppedAvatar(
    context,
    picked,
    onError: onError,
    title: title,
    circular: circular,
  );
}

/// Cropped before upload, not after: the server caps an avatar at 2 MB and a
/// phone photo is routinely past that, so the raw pick simply failed.
Future<Uint8List?> croppedAvatar(
  BuildContext context,
  Uint8List picked, {
  required ValueChanged<String> onError,
  String title = 'Crop your picture',
  bool circular = true,
}) async {
  if (!await canDecodeImage(picked)) {
    onError(unreadableImageMessage);
    return null;
  }
  if (!context.mounted) return null;
  return showAvatarCropSheet(context, picked, title: title, circular: circular);
}

Future<Uint8List?> _taken(
  ProviderContainer container,
  ValueChanged<String> onError,
) async {
  try {
    return await container.read(avatarCameraCaptureProvider)!();
  } catch (e, stack) {
    reportFailure(LogTag.media, 'take an avatar photo', e, stack);
    onError('Could not open the camera.');
    return null;
  }
}

Future<Uint8List?> _file(
  ProviderContainer container,
  AttachmentSource source,
  ValueChanged<String> onError,
) async {
  var whatFailed = 'Could not open the file picker.';
  try {
    final file = await container.read(attachmentPickerProvider(source))();
    whatFailed = 'Could not open that photo.';
    // readAsBytes streams from disk, since eager loading OOMs on a large pick.
    return await file?.readAsBytes();
  } catch (e, stack) {
    reportFailure(LogTag.media, 'pick an avatar file', e, stack);
    onError(whatFailed);
    return null;
  }
}
