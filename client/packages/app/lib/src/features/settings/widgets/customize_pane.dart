// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Name and look: the Space's profile as its invites show it, and the theme
/// new members start with.
library;

import 'package:flutter/material.dart';

import '../../members/widgets/invite_landing_section.dart';
import 'default_theme_section.dart';

class CustomizePane extends StatelessWidget {
  const CustomizePane({super.key});

  @override
  Widget build(BuildContext context) => const Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [InviteLandingSection(), DefaultThemeSection()],
  );
}
