// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// "slim-m.space remembers your Spaces", asked once after signing in there on a
/// new device: nothing is shown or saved before the yes (decision 0174).
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_design_system/design_system.dart';

import '../providers/space_list_providers.dart';

/// Wraps the signed-in shell and asks on top of it, as `WhatsNewGate` does.
class SpaceListQuestionGate extends ConsumerStatefulWidget {
  const SpaceListQuestionGate({required this.child, super.key});

  final Widget child;

  @override
  ConsumerState<SpaceListQuestionGate> createState() =>
      _SpaceListQuestionGateState();
}

class _SpaceListQuestionGateState extends ConsumerState<SpaceListQuestionGate> {
  bool _open = false;

  Future<void> _ask() async {
    if (_open || !mounted) return;
    final keeper = ref.read(spaceListKeeperProvider);
    if (keeper == null || !keeper.asks) return;
    _open = true;
    final show = await showAppSheet<bool>(
      context,
      builder: (context) => _Question(keeper.host.official.host),
    );
    _open = false;
    // Taken off the screen with the shell is no answer: the next shell asks again.
    if (!mounted) return;
    await keeper.answer(show: show ?? false);
  }

  @override
  Widget build(BuildContext context) {
    if (ref.watch(spaceListProvider.select((k) => k?.asks ?? false))) {
      WidgetsBinding.instance.addPostFrameCallback((_) => unawaited(_ask()));
    }
    return widget.child;
  }
}

class _Question extends StatelessWidget {
  const _Question(this.official);

  final String official;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(
      AppSpacing.s16,
      0,
      AppSpacing.s16,
      AppSpacing.s16,
    ),
    child: Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        AppSheetHeader(
          '$official remembers your Spaces',
          caption:
              'They show up here, signed out. The Spaces already on this '
              'device are saved there too, and so are ones you add later.',
          padding: const EdgeInsets.only(bottom: AppSpacing.s16),
        ),
        AppButton(
          label: 'Show them',
          onPressed: () => Navigator.of(context).pop(true),
        ),
        const SizedBox(height: AppSpacing.s8),
        AppButton(
          label: 'Not now',
          variant: AppButtonVariant.ghost,
          onPressed: () => Navigator.of(context).pop(false),
        ),
      ],
    ),
  );
}
