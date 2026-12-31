// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The mark beside the name of somebody copied from elsewhere who has not joined.
library;

import 'package:flutter/material.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart';

import '../providers/move_server_words.dart';

/// The service's own mark and no words, so it never competes with the Bot badge.
class CopiedMark extends StatelessWidget {
  const CopiedMark(this.person, {super.key});

  final api.UserProfile person;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final origin = originOf(person);
    final words = 'Copied from ${origin.label}';
    final (service, tint) = switch (origin) {
      api.ImportOrigin.discord => (BrandService.discord, tokens.textSecondary),
      // Slack's mark keeps its own four colours.
      api.ImportOrigin.slack => (BrandService.slack, null),
    };
    return Tooltip(
      message: words,
      excludeFromSemantics: true,
      child: Semantics(
        container: true,
        image: true,
        label: words,
        child: BrandLogo(
          service,
          size: MediaQuery.textScalerOf(context).scale(AppSizes.icon12),
          monochrome: tint,
        ),
      ),
    );
  }
}
