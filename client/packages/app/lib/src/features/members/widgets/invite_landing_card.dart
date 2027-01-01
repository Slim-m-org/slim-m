// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What someone holding an invite link sees before they have an account: the
/// Space's banner, name, blurb and head count.
///
/// One widget for the join sheet and the admin preview, so what an admin
/// previews is what a visitor gets. The banner is passed in because the two
/// fetch it differently: a visitor has no session, an admin does.
library;

import 'package:flutter/material.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../../format.dart';
import '../../../widgets/dashed_edge.dart';

/// Wide and short, so a phone photo still leaves the text above the fold.
const double kInviteBannerAspect = 3;

/// The widest the card is drawn, the width rule 4 of desktop-vs-mobile.md gives a dialog.
const double kInviteLandingMaxWidth = 460;

/// Large enough to read as the space's mark, small enough to leave the name its line.
const double kInviteIconSize = AppSizes.icon32 + AppSpacing.s8;

class InviteLandingCard extends StatelessWidget {
  const InviteLandingCard({
    super.key,
    required this.name,
    required this.memberCount,
    this.description = '',
    this.banner,
    this.onAddBanner,
    this.icon,
    this.invitedBy,
    this.expiresAt,
    this.use24Hour = false,
    this.host,
  });

  final String name;
  final int memberCount;
  final String description;

  /// Drawn cropped to [kInviteBannerAspect]; null draws no banner at all.
  final Widget? banner;

  /// Offers a slot where a missing banner would be, on the admin's preview only.
  final VoidCallback? onAddBanner;

  /// Drawn at [kInviteIconSize] beside the name; null leaves the name alone.
  final Widget? icon;
  final String? invitedBy;
  final int? expiresAt;
  final bool use24Hour;

  /// The address the card came from, shown under the name, since everything
  /// else on it is what that server says about itself; null shows none.
  final String? host;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final meta = [
      '$memberCount ${memberCount == 1 ? 'member' : 'members'}',
      if (expiresAt != null)
        'Invite expires ${formatDateTime(expiresAt!, use24Hour: use24Hour)}',
    ].join('  -  ');

    return DecoratedBox(
      decoration: BoxDecoration(
        color: tokens.surfaceRaised,
        border: Border.all(color: tokens.borderSubtle),
        borderRadius: BorderRadius.circular(AppRadii.card),
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(AppRadii.card),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            if (banner != null)
              AspectRatio(
                aspectRatio: kInviteBannerAspect,
                child: ExcludeSemantics(child: banner),
              )
            else if (onAddBanner case final add?)
              Padding(
                padding: const EdgeInsets.fromLTRB(
                  AppSpacing.s8,
                  AppSpacing.s8,
                  AppSpacing.s8,
                  0,
                ),
                child: _BannerSlot(onTap: add),
              ),
            Padding(
              padding: const EdgeInsets.all(AppSpacing.s16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (invitedBy != null) ...[
                    Text(
                      '$invitedBy invited you to',
                      style: AppText.caption.copyWith(
                        color: tokens.textSecondary,
                      ),
                    ),
                    const SizedBox(height: AppSpacing.s4),
                  ],
                  Row(
                    children: [
                      if (icon != null) ...[
                        SizedBox.square(
                          dimension: kInviteIconSize,
                          child: icon,
                        ),
                        const SizedBox(width: AppSpacing.s12),
                      ],
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            _title(tokens),
                            if (host case final host?)
                              Text(
                                host,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: AppText.code.copyWith(
                                  color: tokens.textSecondary,
                                ),
                              ),
                          ],
                        ),
                      ),
                    ],
                  ),
                  if (description.isNotEmpty) ...[
                    const SizedBox(height: AppSpacing.s8),
                    Text(
                      description,
                      style: AppText.ui.copyWith(color: tokens.textPrimary),
                    ),
                  ],
                  const SizedBox(height: AppSpacing.s12),
                  Row(
                    children: [
                      Icon(
                        AppIcons.members,
                        size: AppSizes.icon16,
                        color: tokens.textSecondary,
                      ),
                      const SizedBox(width: AppSpacing.s8),
                      Expanded(
                        child: Text(
                          meta,
                          style: AppText.caption.copyWith(
                            color: tokens.textSecondary,
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _title(AppTokens tokens) => Semantics(
    header: true,
    child: Text(
      name,
      maxLines: 2,
      overflow: TextOverflow.ellipsis,
      style: AppText.heading.copyWith(
        color: tokens.textPrimary,
        fontWeight: AppWeights.semi,
      ),
    ),
  );
}

class _BannerSlot extends StatelessWidget {
  const _BannerSlot({required this.onTap});

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    // Its own node, or the press would merge into the page around it.
    return Semantics(
      container: true,
      child: FocusableTapTarget(
        onTap: onTap,
        semanticLabel: 'Add a banner',
        builder: (context, _, hovered) => CustomPaint(
          foregroundPainter: DashedEdge(
            hovered ? tokens.textSecondary : tokens.borderStrong,
          ),
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: AppSpacing.s48),
            child: Center(
              child: ExcludeSemantics(
                child: Text(
                  'Add a banner',
                  style: AppText.caption.copyWith(color: tokens.textSecondary),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
