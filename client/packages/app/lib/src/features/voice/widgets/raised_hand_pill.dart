// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The mark of a raised hand, with its place in the order when there is more than one.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_design_system/design_system.dart';

import '../providers/raised_hands.dart';

/// A call tile's raised hand, for tests to find.
const raisedHandPillKey = ValueKey('participant-raised-hand');

/// What the widest pill and the gap after it take of a tile's top left corner.
const raisedHandRoom = 44.0;

class RaisedHandPill extends ConsumerWidget {
  const RaisedHandPill({
    super.key = raisedHandPillKey,
    required this.identity,
    this.height = 22,
  });

  final String identity;
  final double height;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final place = ref.watch(
      raisedHandOrderProvider.select(
        (order) => order.count > 1 ? order.placeOf(identity) : null,
      ),
    );
    return Container(
      constraints: BoxConstraints(minWidth: height, minHeight: height),
      padding: EdgeInsets.symmetric(horizontal: place == null ? 0 : 6),
      decoration: BoxDecoration(
        color: tokens.accentFill,
        borderRadius: BorderRadius.circular(AppRadii.full),
        // The tile's colour is anybody's, so the pill keeps an edge of its own.
        border: Border.all(color: tokens.accentOn.withValues(alpha: 0.6)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        mainAxisAlignment: MainAxisAlignment.center,
        spacing: 2,
        children: [
          Icon(
            AppIcons.raiseHand,
            size: AppSizes.icon12,
            color: tokens.accentOn,
          ),
          if (place != null)
            Text(
              '$place',
              style: AppText.micro.copyWith(
                color: tokens.accentOn,
                fontWeight: AppWeights.semi,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
        ],
      ),
    );
  }
}
