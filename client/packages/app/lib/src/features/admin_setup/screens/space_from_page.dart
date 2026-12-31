// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Asks a new owner where their group is now, which leads to the page that
/// brings it here.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../first_run/widgets/first_run_frame.dart';
import '../../move_server/providers/move_step.dart';
import '../../move_server/widgets/move_ways.dart';
import '../providers/admin_setup_controller.dart';

class SpaceFromPage extends ConsumerWidget {
  const SpaceFromPage({super.key, required this.step, required this.steps});

  final int step;
  final int steps;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final setup = ref.read(adminSetupControllerProvider.notifier);
    return FirstRunFrame(
      step: step,
      stepCount: steps,
      title: whereIsYourGroup,
      subtitle: weBringItHere,
      skipLabel: 'Do this later',
      onContinue: null,
      onSkip: () => unawaited(setup.skipFrom()),
      body: MoveWays(
        ways: ref.watch(moveWaysProvider),
        topGap: 0,
        onPick: (way) => unawaited(setup.bringFrom(way)),
        onNowhere: () => unawaited(setup.skipFrom()),
      ),
    );
  }
}
