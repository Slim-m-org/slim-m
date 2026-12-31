// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Puts the owner's first questions, and the whole setup when they open it, above the shell once the member welcome is out of the way.
///
/// A question waits while the Space is read only, since no answer could be
/// saved, and is not asked where a server was copied, which brings its answers.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_design_system/design_system.dart' show AppFadeIn;

import '../../../providers/server_info.dart';
import '../../first_run/providers/first_run_controller.dart';
import '../../move_server/providers/move_server_news.dart';
import '../providers/admin_setup_controller.dart';
import 'admin_setup_flow.dart';
import 'space_from_page.dart';
import 'space_name_page.dart';
import 'space_purpose_page.dart';

class AdminSetupGate extends ConsumerWidget {
  const AdminSetupGate({required this.child, super.key});

  final Widget child;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final setup = ref.watch(adminSetupControllerProvider);
    final waits =
        ref.watch(readOnlySpaceProvider) || ref.watch(hasImportProvider);
    final asking = waits ? null : setup.asking;
    final welcoming = ref.watch(
      firstRunControllerProvider.select((s) => s.active),
    );
    final showing = (setup.active || asking != null) && !welcoming;
    return Stack(
      children: [
        // The shell stays mounted so sync carries on; nothing under the setup takes focus, taps or a screen reader.
        Positioned.fill(
          child: ExcludeSemantics(
            excluding: showing,
            child: ExcludeFocus(
              excluding: showing,
              child: IgnorePointer(ignoring: showing, child: child),
            ),
          ),
        ),
        if (showing)
          Positioned.fill(
            child: AppFadeIn(
              offset: 0,
              child: switch (asking) {
                _ when setup.active => const AdminSetupFlow(),
                SetupQuestion.from => SpaceFromPage(
                  step: setup.answered,
                  steps: setup.questions.length,
                ),
                SetupQuestion.purpose => SpacePurposePage(
                  step: setup.answered,
                  steps: setup.questions.length,
                ),
                _ => SpaceNamePage(steps: setup.questions.length),
              },
            ),
          ),
      ],
    );
  }
}
