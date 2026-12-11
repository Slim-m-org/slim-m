// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The draw tool picked on a share, one for the whole call so every share, stage and full screen agree on it.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../voice/providers/voice_flags.dart';

enum ScreenAnnotateTool { pen, ellipse, note, stamp }

/// Dropped when the call changes or ends, and when no share layer is mounted.
final screenAnnotateToolProvider =
    StateProvider.autoDispose<ScreenAnnotateTool?>((ref) {
      ref.watch(voiceFlagsProvider.select((flags) => flags.channelId));
      return null;
    });

/// The one share whose layer takes pointer input for the picked tool, so the other tiles stay usable.
final screenAnnotateEngagedProvider = StateProvider.autoDispose<String?>(
  (ref) => null,
);
