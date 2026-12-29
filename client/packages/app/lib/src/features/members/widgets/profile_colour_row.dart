// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The Identity card's profile colour: `PATCH /me` with the preset index, or
/// with the rgb a custom pick adds. The banner image is a separate choice and
/// is never touched.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../../providers/providers.dart';
import '../providers/member_actions.dart';
import '../providers/profile_colour.dart';
import 'colour_choice_row.dart';
import 'identity_row.dart';
import 'profile_pick_state.dart';

class ProfileColourRow extends ConsumerStatefulWidget {
  const ProfileColourRow({super.key});

  @override
  ConsumerState<ProfileColourRow> createState() => _ProfileColourRowState();
}

/// A preset, and the colour it only stands near when that is a custom one.
typedef _Pick = ({int preset, int? rgb});

class _ProfileColourRowState extends ConsumerState<ProfileColourRow>
    with ProfilePickState<ProfileColourRow, _Pick> {
  @override
  String get savingWhat => 'save the profile colour';

  /// A preset sends only the index, which clears any custom colour server-side.
  @override
  Future<Object?> sendPick(MemberActions actions, _Pick pick) =>
      actions.updateMe(profileColor: pick.preset, profileColorRgb: pick.rgb);

  void _setPreset(int index) => savePick((preset: index, rgb: null));

  /// The nearest preset rides along so older clients still draw something close.
  void _setCustom(Color colour) => savePick((
    preset: nearestColourIndex(colour, AppCanvasColors.cursors),
    rgb: rgbOf(colour),
  ));

  @override
  Widget build(BuildContext context) {
    followServer();
    final me = ref.watch(meProvider).valueOrNull;
    final shown = picked;
    final custom = shown == null ? me?.profileColorRgb : shown.rgb;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const IdentityRow(
          title: 'Ring, initials, card, call glow and cursor',
          caption: 'Profile colour',
          trailing: [],
        ),
        ColourChoiceRow(
          label: 'Profile colour',
          preset: custom == null ? shown?.preset ?? me?.profileColor : null,
          custom: profileColourOf(rgb: custom),
          onPreset: me == null ? null : _setPreset,
          onCustom: me == null ? null : _setCustom,
          pickerStart:
              profileColourOf(index: me?.profileColor, rgb: custom) ??
              AppCanvasColors.cursors.first,
          error: pickError,
          onDismissError: dismissPickError,
        ),
      ],
    );
  }
}
