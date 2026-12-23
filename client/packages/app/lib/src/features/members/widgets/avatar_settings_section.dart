// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Settings > Profile's "Identity" card: picture, display name and username.
///
/// Change opens `showAvatarPhotoMenu`: take, choose, browse, remove. Choose
/// and browse stay two rows because a Photos-only pick cannot reach a picture
/// that arrived by download or AirDrop. See `attachment_picker.dart`.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../../providers/providers.dart';
import '../../messages/widgets/image_drop_zone.dart';
import 'avatar_photo_menu.dart';
import 'avatar_pick.dart';
import 'banner_settings_row.dart';
import 'profile_colour_row.dart';
import 'identity_row.dart';
import 'edit_display_name_sheet.dart';
import '../../../widgets/run_guarded.dart';
import '../../settings/widgets/settings_section_header.dart';
import 'user_avatar.dart';
import '../providers/member_actions.dart';

const double _avatarSize = AppAvatarSize.s40;

class AvatarSettingsSection extends ConsumerStatefulWidget {
  const AvatarSettingsSection({super.key});

  @override
  ConsumerState<AvatarSettingsSection> createState() =>
      _AvatarSettingsSectionState();
}

class _AvatarSettingsSectionState extends ConsumerState<AvatarSettingsSection>
    with GuardedActionState<AvatarSettingsSection> {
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
    if (action == AvatarPhotoAction.remove) return _remove();
    await _upload(await pickAvatar(context, action, onError: setActionError));
  }

  Future<void> _dropped(Uint8List picked) async =>
      _upload(await croppedAvatar(context, picked, onError: setActionError));

  Future<void> _upload(Uint8List? bytes) async {
    if (bytes == null || !mounted) return;
    setState(() => _busy = true);
    final ok = await guard(
      whatFailed: 'upload the avatar',
      action: () => ref.read(memberActionsProvider).uploadAvatar(bytes),
    );
    if (!mounted) return;
    setState(() => _busy = false);
    if (ok) ref.invalidate(meProvider);
  }

  Future<void> _remove() async {
    setState(() => _busy = true);
    final ok = await guard(
      whatFailed: 'remove the avatar',
      action: () => ref.read(memberActionsProvider).deleteAvatar(),
    );
    if (!mounted) return;
    setState(() => _busy = false);
    if (ok) ref.invalidate(meProvider);
  }

  @override
  Widget build(BuildContext context) {
    final me = ref.watch(meProvider).valueOrNull;
    final hasAvatar = me?.avatarUpdatedAt != null;
    final enabled = me != null && !_busy;

    return ImageDropZone(
      enabled: enabled,
      label: 'Drop to set your picture',
      onImage: (bytes, _) => unawaited(_dropped(bytes)),
      onRejected: setActionError,
      child: SettingsSectionCard(
        title: 'Identity',
        topGap: kDenseSectionTopGap,
        children: [
          IdentityRow(
            leading: ExcludeSemantics(
              child: Stack(
                alignment: Alignment.center,
                children: [
                  UserAvatar(
                    userId: me?.id,
                    name: me?.displayName ?? '',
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
                  semanticLabel: 'Change profile picture',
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
          const BannerSettingsRow(),
          const ProfileColourRow(),
          IdentityRow(
            caption: 'Display name',
            title: me?.displayName ?? '',
            trailing: [
              AppButton(
                label: 'Edit',
                semanticLabel: 'Edit display name',
                onPressed: me == null
                    ? null
                    : () => unawaited(
                        showEditDisplayNameSheet(context, me.displayName),
                      ),
              ),
            ],
          ),
          IdentityRow(
            caption: 'Username',
            title: me == null ? '' : '@${me.username}',
            mono: true,
            trailing: [
              AppIconButton(
                icon: AppIcons.copy,
                semanticLabel: 'Copy username',
                tooltip: 'Copy username',
                iconSize: AppSizes.icon16,
                onPressed: me == null
                    ? null
                    : () => unawaited(
                        Clipboard.setData(
                          ClipboardData(text: '@${me.username}'),
                        ),
                      ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
