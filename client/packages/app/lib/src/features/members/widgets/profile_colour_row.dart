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

  /// The index alone would clear the exact colour server-side, so both go.
  @override
  Future<Object?> sendPick(MemberActions actions, _Pick pick) =>
      actions.updateMe(profileColor: pick.preset, profileColorRgb: pick.rgb);

  /// The nearest preset rides along so older clients still draw something close.
  void _setColour(Color colour) => savePick((
    preset: nearestColourIndex(colour, AppCanvasColors.cursors),
    rgb: rgbOf(colour),
  ));

  @override
  Widget build(BuildContext context) {
    followServer();
    final me = ref.watch(meProvider).valueOrNull;
    final shown = picked;
    final rgb = shown == null ? me?.profileColorRgb : shown.rgb;
    return ColourChoiceRow(
      label: 'Profile colour',
      colour: me == null
          ? null
          : profileColourOf(
                  index: shown?.preset ?? me.profileColor,
                  rgb: rgb,
                ) ??
                defaultProfileColour(me.id),
      onPicked: _setColour,
      error: pickError,
      onDismissError: dismissPickError,
    );
  }
}
