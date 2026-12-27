// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The home indicator's strip under a phone's lowest bar.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../../widgets/bottom_edge_safe_area.dart';
import '../../accounts/providers/account_providers.dart';
import '../providers/voice_flags.dart';

/// Whether `VoiceStripIndicator` has a call to show, here or in another community.
final callStripShowsProvider = Provider.autoDispose<bool>(
  (ref) =>
      ref.watch(voiceFlagsProvider.select((v) => v.callLive)) ||
      ref.watch(accountsSnapshotProvider.select((a) => a.callElsewhere)) !=
          null,
);

/// The bottom inset, clear, or in a strip's own fill while one [stands] on it,
/// so the strip runs to the screen's edge.
class StripEdge extends StatelessWidget {
  const StripEdge({super.key, required this.stands, this.tucked = false});

  final bool stands;

  /// Keeps [bottomEdgeInset] of the inset instead of all of it.
  final bool tucked;

  @override
  Widget build(BuildContext context) {
    final inset = MediaQuery.paddingOf(context).bottom;
    return ColoredBox(
      color: stands
          ? Theme.of(context).extension<AppTokens>()!.surfaceSunken
          : Colors.transparent,
      child: SizedBox(
        width: double.infinity,
        height: tucked ? bottomEdgeInset(inset) : inset,
      ),
    );
  }
}
