// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Settings on a wide window: the nav with the title and the way back on the
/// left, the open page on the right.
library;

import 'package:flutter/material.dart';
import 'package:slimm_design_system/design_system.dart';

import 'settings_panes_chrome.dart';

/// Without an app bar: the nav carries the title, the page its own heading and
/// close. Each side is a focus group, so Tab walks one before the other.
class SettingsWideFrame extends StatelessWidget {
  const SettingsWideFrame({
    super.key,
    required this.title,
    required this.backTooltip,
    required this.backFallback,
    required this.onBack,
    required this.nav,
    required this.page,
  });

  final String title;
  final String backTooltip;
  final String backFallback;
  final VoidCallback onBack;
  final Widget nav;
  final Widget page;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    return Scaffold(
      body: SafeArea(
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SizedBox(
              width: 240,
              child: FocusTraversalGroup(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: tokens.surfaceSunken,
                    border: Border(
                      right: BorderSide(color: tokens.borderSubtle),
                    ),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(
                      AppSpacing.s12,
                      AppSpacing.s16,
                      AppSpacing.s12,
                      AppSpacing.s16,
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        NavHeader(
                          title: title,
                          backTooltip: backTooltip,
                          backFallback: backFallback,
                          onBack: onBack,
                        ),
                        Expanded(child: nav),
                      ],
                    ),
                  ),
                ),
              ),
            ),
            Expanded(child: FocusTraversalGroup(child: page)),
          ],
        ),
      ),
    );
  }
}
