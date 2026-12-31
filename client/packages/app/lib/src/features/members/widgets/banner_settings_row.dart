// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The rows for a profile's wide pictures: your banner, and a bot's banner and
/// call tile picture. With no banner the band follows the profile colour, which
/// has its own row; your own call tile has one too.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../../widgets/run_guarded.dart';
import '../providers/picture_owner.dart';
import 'identity_row.dart';
import 'wide_picture_flow.dart';

class BannerSettingsRow extends StatelessWidget {
  const BannerSettingsRow({super.key, this.botId});

  /// The bot whose banner this is; null is your own.
  final String? botId;

  @override
  Widget build(BuildContext context) => _WidePictureRow(
    which: WidePicture.banner,
    caption: 'Banner',
    none: botId == null ? 'Follows profile colour' : 'None',
    keyName: 'banner',
    botId: botId,
  );
}

/// What a bot's tile stands on in a call, beside [BannerSettingsRow] in its sheet.
class BotCallTileRow extends StatelessWidget {
  const BotCallTileRow({super.key, required this.botId});

  final String botId;

  @override
  Widget build(BuildContext context) => _WidePictureRow(
    which: WidePicture.callTile,
    caption: 'Tile in calls',
    none: 'No picture of its own',
    keyName: 'call-tile',
    botId: botId,
  );
}

class _WidePictureRow extends ConsumerStatefulWidget {
  const _WidePictureRow({
    required this.which,
    required this.caption,
    required this.none,
    required this.keyName,
    required this.botId,
  });

  final WidePicture which;
  final String caption;

  /// What the row says without a picture.
  final String none;
  final String keyName;
  final String? botId;

  @override
  ConsumerState<_WidePictureRow> createState() => _WidePictureRowState();
}

class _WidePictureRowState extends ConsumerState<_WidePictureRow>
    with
        GuardedActionState<_WidePictureRow>,
        WidePictureState<_WidePictureRow> {
  @override
  WidePicture get which => widget.which;

  @override
  String? get botId => widget.botId;

  @override
  Widget build(BuildContext context) {
    final owner = ref.watch(pictureOwnerProvider(botId));
    final isSet =
        switch (which) {
          WidePicture.banner => owner?.bannerUpdatedAt,
          WidePicture.callTile => owner?.callTilePictureUpdatedAt,
        } !=
        null;
    final enabled = owner != null && !pictureBusy;
    final whose = botId == null
        ? 'profile'
        : "${owner?.displayName ?? 'bot'}'s";
    final (what, image) = switch (which) {
      WidePicture.banner => ('banner', 'banner image'),
      WidePicture.callTile => ('call tile picture', 'call tile picture'),
    };
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        IdentityRow(
          title: !isSet
              ? widget.none
              : which == WidePicture.callTile && owner!.tilePictureUnused
              ? 'Image, not in use'
              : 'Image',
          caption: widget.caption,
          trailing: [
            if (isSet)
              AppButton(
                key: Key('${widget.keyName}-remove'),
                label: 'Remove',
                semanticLabel: 'Remove $whose $what',
                onPressed: enabled ? () => unawaited(removePicture()) : null,
              ),
            AppButton(
              key: Key('${widget.keyName}-image-button'),
              label: isSet ? 'Change' : 'Add image',
              semanticLabel: '${isSet ? 'Change' : 'Add'} $whose $image',
              onPressed: enabled ? () => unawaited(choosePicture()) : null,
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
