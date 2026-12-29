// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What the Space is for, and how it presents itself to someone new: its
/// profile and invite landing page, the theme it starts them with, and the
/// welcome message.
library;

import 'package:flutter/material.dart';

import '../../members/widgets/invite_landing_section.dart';
import 'default_theme_section.dart';
import 'space_purpose_section.dart';
import 'welcome_section.dart';

class CustomizePane extends StatelessWidget {
  const CustomizePane({super.key});

  @override
  Widget build(BuildContext context) => const Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      SpacePurposeSection(),
      InviteLandingSection(),
      DefaultThemeSection(),
      WelcomeSection(),
    ],
  );
}
