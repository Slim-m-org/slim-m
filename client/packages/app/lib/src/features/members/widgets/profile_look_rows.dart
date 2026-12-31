// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The Identity card's two choices about how others see you: the ring on your
/// profile card, with its colour under it, and what your call tile stands on.
/// A server that cannot keep them gets the colour alone.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart';

import '../../../providers/providers.dart';
import '../../../widgets/run_guarded.dart';
import '../../settings/widgets/settings_section_header.dart';
import '../../settings/widgets/settings_segmented_row.dart';
import '../../settings/widgets/settings_select_row.dart' show SettingsChoice;
import '../../settings/widgets/settings_toggle_row.dart';
import '../../voice/widgets/call_tile_preview.dart';
import '../providers/member_actions.dart';
import '../providers/profile_colour.dart';
import 'colour_choice_row.dart';
import 'profile_colour_row.dart';
import 'profile_pick_state.dart';
import 'wide_picture_flow.dart';

class ProfileRingRow extends ConsumerStatefulWidget {
  const ProfileRingRow({super.key});

  @override
  ConsumerState<ProfileRingRow> createState() => _ProfileRingRowState();
}

class _ProfileRingRowState extends ConsumerState<ProfileRingRow>
    with ProfilePickState<ProfileRingRow, bool> {
  @override
  String get savingWhat => 'save the ring';

  @override
  Future<Object?> sendPick(MemberActions actions, bool pick) =>
      actions.updateMe(profileRing: pick);

  @override
  Widget build(BuildContext context) {
    followServer();
    final me = ref.watch(meProvider).valueOrNull;
    if (me?.callTile == null) return const ProfileColourRow();
    final ring = picked ?? me!.profileRing;
    // One child of the card, so no hairline parts the colour from its switch.
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _WithError(
          error: pickError,
          onDismiss: dismissPickError,
          child: SettingsToggleRow(
            label: 'Ring around your picture',
            description: 'On your profile card, in your colour.',
            semanticLabel: 'Ring around your picture',
            value: ring,
            onChanged: savePick,
          ),
        ),
        if (ring) const ProfileColourRow(),
      ],
    );
  }
}

class CallTileRow extends ConsumerStatefulWidget {
  const CallTileRow({super.key});

  @override
  ConsumerState<CallTileRow> createState() => _CallTileRowState();
}

/// A ground, and the colour picked for [api.CallTileGround.color]; null leaves the colour as it is.
typedef _Pick = ({api.CallTileGround ground, int? rgb});

class _CallTileRowState extends ConsumerState<CallTileRow>
    with
        ProfilePickState<CallTileRow, _Pick>,
        GuardedActionState<CallTileRow>,
        WidePictureState<CallTileRow> {
  @override
  WidePicture get which => WidePicture.callTile;

  @override
  String get savingWhat => 'save your call tile';

  @override
  Future<Object?> sendPick(MemberActions actions, _Pick pick) =>
      actions.updateMe(callTile: pick.ground, callTileRgb: pick.rgb);

  /// The server keeps the colour while the tile is something else, so a waiting one is not lost to a newer ground.
  @override
  _Pick mergePick(_Pick before, _Pick next) =>
      (ground: next.ground, rgb: next.rgb ?? before.rgb);

  void _save(api.CallTileGround ground, int? rgb) {
    clearActionError();
    savePick((ground: ground, rgb: rgb));
  }

  /// A picture to be is asked for first; the server puts it on the tile with the upload.
  void _choose(api.Me me, api.CallTileGround ground) {
    final needsOne =
        ground == api.CallTileGround.picture &&
        me.callTilePictureUpdatedAt == null;
    if (!needsOne) return _save(ground, null);
    dismissPickError();
    unawaited(choosePicture());
  }

  void _dismissErrors() {
    dismissPickError();
    clearActionError();
  }

  @override
  Widget build(BuildContext context) {
    followServer();
    final me = ref.watch(meProvider).valueOrNull;
    final ground = picked?.ground ?? me?.callTile;
    if (me == null || ground == null) return const SizedBox.shrink();
    final rgb = picked?.rgb ?? me.callTileRgb;
    final saving = pictureBusy ? 'Saving your picture.' : null;
    final shown = pictureUploading ? api.CallTileGround.picture : ground;
    return _WithError(
      error: pickError ?? actionError,
      onDismiss: _dismissErrors,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SettingsSegmentedRow<api.CallTileGround>(
            label: 'Your tile in calls',
            description: 'Everyone in the call sees it.',
            footnote: saving,
            footnoteIsLive: true,
            value: shown,
            choices: [
              const SettingsChoice(
                value: api.CallTileGround.banner,
                label: 'Your banner',
              ),
              // An older server refuses the word, so it is not on offer there.
              if (me.keepsCallTilePicture)
                const SettingsChoice(
                  value: api.CallTileGround.picture,
                  label: 'A picture',
                ),
              const SettingsChoice(
                value: api.CallTileGround.color,
                label: 'A colour',
              ),
              const SettingsChoice(
                value: api.CallTileGround.plain,
                label: 'Plain',
              ),
            ],
            // Ignored while saving, for the upload's answer would win over a later tap.
            onChanged: (choice) {
              if (!pictureBusy) _choose(me, choice);
            },
          ),
          if (shown == api.CallTileGround.picture &&
              me.callTilePictureUpdatedAt != null)
            _TilePictureEditor(
              me: me,
              onChange: pictureBusy ? null : () => unawaited(choosePicture()),
              onRemove: pictureBusy ? null : () => unawaited(removePicture()),
            ),
          if (shown == api.CallTileGround.color) _colours(me, rgb),
        ],
      ),
    );
  }

  Widget _colours(api.Me me, int? rgb) {
    // Until a colour is picked for the tile it is the profile colour, so that is what shows.
    final colour =
        profileColourOf(
          index: me.profileColor,
          rgb: rgb ?? me.profileColorRgb,
        ) ??
        defaultProfileColour(me.id);
    return ColourChoiceRow(
      label: 'Tile colour',
      colour: colour,
      onPicked: (c) => _save(api.CallTileGround.color, rgbOf(c)),
    );
  }
}

/// The tile as the others in a call get it, and what may be done with its picture.
class _TilePictureEditor extends StatelessWidget {
  const _TilePictureEditor({
    required this.me,
    required this.onChange,
    required this.onRemove,
  });

  final api.Me me;
  final VoidCallback? onChange;
  final VoidCallback? onRemove;

  @override
  Widget build(BuildContext context) {
    final inset = SettingsRowMetrics.of(context).inset;
    return Padding(
      padding: EdgeInsets.fromLTRB(inset, 0, inset, AppSpacing.s12),
      child: Wrap(
        spacing: AppSpacing.s16,
        runSpacing: AppSpacing.s12,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          CallTilePreview(
            label: 'How your tile looks in a call',
            // From your own account, which is read again after an upload; the shared profile waits for the live event.
            profile: api.UserProfile(
              id: me.id,
              username: me.username,
              displayName: me.displayName,
              createdAt: me.createdAt,
              avatarUpdatedAt: me.avatarUpdatedAt,
              bannerUpdatedAt: me.bannerUpdatedAt,
              profileColor: me.profileColor,
              profileColorRgb: me.profileColorRgb,
              callTile: api.CallTileGround.picture,
              callTilePictureUpdatedAt: me.callTilePictureUpdatedAt,
            ),
          ),
          Wrap(
            spacing: AppSpacing.s8,
            runSpacing: AppSpacing.s8,
            children: [
              AppButton(
                key: const Key('call-tile-remove'),
                label: 'Remove',
                semanticLabel: 'Remove your call tile picture',
                onPressed: onRemove,
              ),
              AppButton(
                key: const Key('call-tile-image-button'),
                label: 'Change',
                semanticLabel: 'Change your call tile picture',
                onPressed: onChange,
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// [child] with the reason a save failed under it.
class _WithError extends StatelessWidget {
  const _WithError({
    required this.error,
    required this.onDismiss,
    required this.child,
  });

  final String? error;
  final VoidCallback onDismiss;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final message = error;
    if (message == null) return child;
    final inset = SettingsRowMetrics.of(context).inset;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        child,
        Padding(
          padding: EdgeInsets.fromLTRB(inset, 0, inset, AppSpacing.s12),
          child: AppErrorState(message: message, onDismiss: onDismiss),
        ),
      ],
    );
  }
}
