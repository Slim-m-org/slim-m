// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The per-device size of the reaction chips under a message.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../../providers/preference_controller.dart';

const reactionSizeKey = 'slimm.appearance.reaction_size';

enum ReactionSize {
  small(12),
  standard(AppChip.defaultEmojiSize),
  large(18),
  extraLarge(24);

  const ReactionSize(this._emoji);

  final double _emoji;

  /// Standard is a notch larger on a phone, where the chips are touched.
  double emojiSize({required bool compact}) =>
      this == standard && compact ? 16 : _emoji;
}

class ReactionSizeController extends EnumPreferenceController<ReactionSize> {
  ReactionSizeController(super.ref)
    : super(
        storageKey: reactionSizeKey,
        choices: ReactionSize.values,
        fallback: ReactionSize.standard,
      );
}

final reactionSizeControllerProvider =
    StateNotifierProvider<ReactionSizeController, ReactionSize>(
      ReactionSizeController.new,
    );
