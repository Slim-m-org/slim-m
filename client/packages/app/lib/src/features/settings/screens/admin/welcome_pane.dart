// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What somebody new meets: the rules to accept and the welcome message.
library;

import 'package:flutter/material.dart';

import '../../widgets/join_gate_section.dart';
import '../../widgets/welcome_section.dart';

class WelcomePane extends StatelessWidget {
  const WelcomePane({super.key});

  @override
  Widget build(BuildContext context) => const Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [JoinGateSection(), WelcomeSection()],
  );
}
