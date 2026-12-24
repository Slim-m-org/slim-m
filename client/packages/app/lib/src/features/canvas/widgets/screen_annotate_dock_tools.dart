// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The draw tools as a row of the call dock, over a share opened full screen.
///
/// It only picks: the pick is the call's shared one, and the share's own layer
/// draws with it.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../screen_overlay/providers/screen_annotation_consent.dart';
import '../../screen_overlay/providers/screen_annotation_feed.dart';
import '../providers/armed_stamp.dart';
import '../providers/screen_annotate_tool.dart';
import 'screen_annotate_toolbar.dart';
import 'screen_stamp_tools.dart';

class ScreenAnnotateDockTools extends ConsumerWidget {
  const ScreenAnnotateDockTools({
    super.key,
    required this.sharerId,
    required this.sharerName,
    required this.consent,
  });

  final String sharerId;
  final String sharerName;
  final SharerConsent consent;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tool = ref.watch(screenAnnotateToolProvider);
    final stamps = ScreenStampTools(
      ref: ref,
      sharerId: sharerId,
      feed: ref.watch(screenAnnotationFeedProvider),
      // Picking one can refuse nothing; placing it is the layer's, which says why itself.
      onRefusal: (_) {},
    );
    void pick(ScreenAnnotateTool? next) {
      ref.read(screenAnnotateToolProvider.notifier).state = next;
      if (next == null) return;
      ref.read(screenAnnotateEngagedProvider.notifier).state = sharerId;
    }

    void choose(BuildContext anchor) => stamps.choose(
      anchor,
      onPicked: () {
        if (context.mounted) pick(ScreenAnnotateTool.stamp);
      },
    );

    return ScreenAnnotateToolbar(
      inDock: true,
      sharerName: sharerName,
      tool: tool,
      onChanged: pick,
      onStamp: stamps.takes(consent)
          ? (anchor) {
              if (tool == ScreenAnnotateTool.stamp) {
                pick(null);
              } else if (ref.read(armedStampProvider).content == null) {
                choose(anchor);
              } else {
                pick(ScreenAnnotateTool.stamp);
              }
            }
          : null,
      onChooseStamp: choose,
    );
  }
}
