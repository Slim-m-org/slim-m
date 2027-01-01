// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What stands in the composer's place while the rules are still to be accepted.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../../routing/breakpoints.dart';
import '../providers/join_gate_providers.dart';
import 'rules_gate_banner_host.dart';

class RulesComposerBar extends ConsumerStatefulWidget {
  const RulesComposerBar({super.key});

  static const String message = 'Accept the rules to start chatting.';

  @override
  ConsumerState<RulesComposerBar> createState() => _RulesComposerBarState();
}

class _RulesComposerBarState extends ConsumerState<RulesComposerBar> {
  late final StateController<int> _shown;

  @override
  void initState() {
    super.initState();
    _shown = ref.read(rulesBarsShownProvider.notifier);
    _count(1);
  }

  @override
  void dispose() {
    _count(-1);
    super.dispose();
  }

  /// After the frame, as a provider may not change while the tree builds.
  void _count(int by) => WidgetsBinding.instance.addPostFrameCallback((_) {
    if (_shown.mounted) _shown.state += by;
  });

  @override
  Widget build(BuildContext context) {
    // Holds the count while this bar is up, without rebuilding on it.
    ref.watch(rulesBarsShownProvider.select((_) => null));
    final tokens = Theme.of(context).extension<AppTokens>()!;
    return SafeArea(
      top: false,
      child: Padding(
        padding: EdgeInsets.fromLTRB(
          paneGutterOf(context),
          0,
          paneGutterOf(context),
          AppSpacing.s8,
        ),
        child: AppCallout(
          tone: AppCalloutTone.accent,
          icon: AppIcons.shield,
          centred: true,
          child: Wrap(
            spacing: AppSpacing.s12,
            runSpacing: AppSpacing.s8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text(
                RulesComposerBar.message,
                style: TextStyle(color: tokens.textPrimary),
              ),
              const ReadRulesButton(),
            ],
          ),
        ),
      ),
    );
  }
}
