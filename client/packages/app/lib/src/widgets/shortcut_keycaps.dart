// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// An action's keys as keycaps, as this system names them: Cmd on Apple, Ctrl elsewhere.
library;

import 'package:flutter/material.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_platform/platform.dart';

class ShortcutKeycaps extends StatelessWidget {
  const ShortcutKeycaps(this.action, {super.key});

  final AppAction action;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (final (i, key) in describeAppAction(action).indexed) ...[
          if (i > 0)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 2),
              child: Text(
                '+',
                style: AppText.micro.copyWith(color: tokens.textSecondary),
              ),
            ),
          AppKbd(key),
        ],
      ],
    );
  }
}
