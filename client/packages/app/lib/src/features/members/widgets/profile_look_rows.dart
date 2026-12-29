// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The Identity card's two choices about how others see you: the ring on your
/// profile card and what your call tile stands on. Neither shows on a server
/// that cannot keep them.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart';

import '../../../providers/providers.dart';
import '../../settings/widgets/settings_section_header.dart';
import '../../settings/widgets/settings_segmented_row.dart';
import '../../settings/widgets/settings_select_row.dart' show SettingsChoice;
import '../../settings/widgets/settings_toggle_row.dart';
import '../providers/member_actions.dart';
import '../providers/profile_colour.dart';
import 'colour_choice_row.dart';
import 'profile_pick_state.dart';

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
    if (me?.callTile == null) return const SizedBox.shrink();
    return _WithError(
      error: pickError,
      onDismiss: dismissPickError,
      child: SettingsToggleRow(
        label: 'Ring around your picture',
        description: 'On your profile card, in your colour.',
        semanticLabel: 'Ring around your picture',
        value: picked ?? me!.profileRing,
        onChanged: savePick,
      ),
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
    with ProfilePickState<CallTileRow, _Pick> {
  @override
  String get savingWhat => 'save your call tile';

  @override
  Future<Object?> sendPick(MemberActions actions, _Pick pick) =>
      actions.updateMe(callTile: pick.ground, callTileRgb: pick.rgb);

  /// The server keeps the colour while the tile is something else, so a waiting one is not lost to a newer ground.
  @override
  _Pick mergePick(_Pick before, _Pick next) =>
      (ground: next.ground, rgb: next.rgb ?? before.rgb);

  void _save(api.CallTileGround ground, int? rgb) =>
      savePick((ground: ground, rgb: rgb));

  @override
  Widget build(BuildContext context) {
    followServer();
    final me = ref.watch(meProvider).valueOrNull;
    final ground = picked?.ground ?? me?.callTile;
    if (me == null || ground == null) return const SizedBox.shrink();
    final rgb = picked?.rgb ?? me.callTileRgb;
    return _WithError(
      error: pickError,
      onDismiss: dismissPickError,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SettingsSegmentedRow<api.CallTileGround>(
            label: 'Your tile in calls',
            description: 'Everyone in the call sees it.',
            value: ground,
            choices: const [
              SettingsChoice(
                value: api.CallTileGround.banner,
                label: 'Your banner',
              ),
              SettingsChoice(
                value: api.CallTileGround.color,
                label: 'A colour',
              ),
              SettingsChoice(value: api.CallTileGround.plain, label: 'Plain'),
            ],
            onChanged: (choice) => _save(choice, null),
          ),
          if (ground == api.CallTileGround.color) _colours(me, rgb),
        ],
      ),
    );
  }

  Widget _colours(api.Me me, int? rgb) {
    // Until a colour is picked for the tile it is the profile colour, so that is what shows as chosen.
    final colour =
        profileColourOf(
          index: me.profileColor,
          rgb: rgb ?? me.profileColorRgb,
        ) ??
        defaultProfileColour(me.id);
    final preset = AppCanvasColors.cursors.indexWhere(
      (c) => rgbOf(c) == rgbOf(colour),
    );
    return ColourChoiceRow(
      label: 'Tile colour',
      preset: preset < 0 ? null : preset,
      custom: preset < 0 ? colour : null,
      onPreset: (i) =>
          _save(api.CallTileGround.color, rgbOf(AppCanvasColors.cursors[i])),
      onCustom: (c) => _save(api.CallTileGround.color, rgbOf(c)),
      pickerStart: colour,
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
