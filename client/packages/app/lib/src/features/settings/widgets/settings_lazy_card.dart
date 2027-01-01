// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A [SettingsSectionCard] for a list with no fixed end: a sliver that builds
/// its rows as they scroll in, in the same card.
library;

import 'package:flutter/material.dart';
import 'package:slimm_design_system/design_system.dart';

import 'settings_hairline.dart';

class SliverSettingsCard extends StatelessWidget {
  const SliverSettingsCard({
    super.key,
    required this.itemCount,
    required this.itemBuilder,
  });

  final int itemCount;
  final IndexedWidgetBuilder itemBuilder;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    return DecoratedSliver(
      decoration: BoxDecoration(
        color: tokens.surfaceRaised,
        borderRadius: BorderRadius.circular(AppRadii.card),
        border: Border.all(color: tokens.borderSubtle),
      ),
      sliver: SliverPadding(
        padding: const EdgeInsets.all(1),
        sliver: SliverList.builder(
          itemCount: itemCount,
          itemBuilder: (context, i) {
            final item = itemBuilder(context, i);
            return _CardedRow(
              key: item.key,
              isFirst: i == 0,
              isLast: i == itemCount - 1,
              child: item,
            );
          },
        ),
      ),
    );
  }
}

/// A hairline above every row but the first, and the card's corners at both ends.
class _CardedRow extends StatelessWidget {
  const _CardedRow({
    super.key,
    required this.isFirst,
    required this.isLast,
    required this.child,
  });

  final bool isFirst;
  final bool isLast;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    const corner = Radius.circular(AppRadii.card - 1);
    return ClipRRect(
      borderRadius: BorderRadius.vertical(
        top: isFirst ? corner : Radius.zero,
        bottom: isLast ? corner : Radius.zero,
      ),
      // An ink row paints on the nearest Material, which would be under the card.
      child: Material(
        type: MaterialType.transparency,
        child: AppRaisedSurfaceScope(
          child: AppStrongLabelScope(
            child: AppCardRowScope(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [if (!isFirst) const SettingsHairline(), child],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
