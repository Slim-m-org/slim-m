// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Says on a member's profile that a moderator muted or deafened them in calls.
library;

import 'package:flutter/material.dart';
import 'package:slimm_design_system/design_system.dart';

/// Offers "Lift" only to somebody who can lift it, like the timeout badge above it.
class MemberVoiceSilenceBadge extends StatelessWidget {
  const MemberVoiceSilenceBadge({
    super.key,
    required this.muted,
    required this.deafened,
    this.onLift,
  });

  final bool muted;
  final bool deafened;
  final VoidCallback? onLift;

  String get _label => switch ((muted, deafened)) {
    (true, true) => 'Muted and deafened in every call',
    (false, true) => 'Deafened in every call',
    _ => 'Muted in every call',
  };

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.s16,
        0,
        AppSpacing.s16,
        AppSpacing.s12,
      ),
      child: AppCallout(
        icon: deafened ? AppIcons.headphonesOff : AppIcons.micOff,
        child: Row(
          children: [
            Expanded(
              child: Text(
                _label,
                style: AppText.caption.copyWith(color: tokens.warnText),
              ),
            ),
            if (onLift != null)
              Padding(
                padding: const EdgeInsets.only(left: AppSpacing.s8),
                child: AppButton(
                  label: 'Lift',
                  semanticLabel: 'Lift: $_label',
                  variant: AppButtonVariant.ghost,
                  size: AppButtonSize.sm,
                  onPressed: onLift,
                ),
              ),
          ],
        ),
      ),
    );
  }
}
