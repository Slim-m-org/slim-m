// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What stands where a player would when a video cannot play, with the way out to YouTube.
library;

import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../../external_link.dart';
import '../providers/embedded_video_player.dart';

class VideoFailureState extends StatelessWidget {
  const VideoFailureState({
    super.key,
    required this.failure,
    required this.url,
  });

  /// Null where there is no player at all.
  final VideoFailed? failure;
  final String url;

  @override
  Widget build(BuildContext context) => AppErrorState(
    message: failure?.message ?? unplayableVideoMessage,
    retryLabel: openOnYoutubeLabel,
    onRetry: () => unawaited(openExternalHttpUrl(url)),
  );
}
