// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A rail section header that opens everything its section lists.
library;

import 'package:flutter/material.dart';
import 'package:slimm_design_system/design_system.dart';

/// The header as a button: the name, a chevron when the section leaves some
/// out, then how many of those are unread.
class SectionOpenButton extends StatelessWidget {
  const SectionOpenButton({
    super.key,
    required this.name,
    required this.open,
    required this.child,
  });

  final String name;
  final ({VoidCallback onOpen, bool more, int unread}) open;
  final Widget child;

  Widget _content(BuildContext context, double width) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final fit = _fit(context, width);
    return Row(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.baseline,
      textBaseline: TextBaseline.alphabetic,
      spacing: AppSpacing.s4,
      children: [
        Flexible(
          child: Row(
            mainAxisSize: MainAxisSize.min,
            spacing: AppSpacing.s4,
            children: [
              Flexible(child: child),
              if (fit.chevron)
                Icon(
                  AppIcons.chevronRight,
                  size: AppSizes.icon16,
                  color: tokens.textSecondary,
                ),
            ],
          ),
        ),
        if (fit.count case final count?)
          Text(
            count,
            maxLines: 1,
            style: AppText.micro.copyWith(color: tokens.textPrimary),
          ),
      ],
    );
  }

  /// What fits beside a whole name. A pointer's narrow rail gives up the
  /// chevron before any word, since "4 unread" alone reads as the total.
  ({bool chevron, String? count}) _fit(BuildContext context, double width) {
    double measure(String text, TextStyle style) {
      final painter = TextPainter(
        text: TextSpan(
          text: text,
          style: DefaultTextStyle.of(context).style.merge(style),
        ),
        textDirection: Directionality.of(context),
        textScaler: MediaQuery.textScalerOf(context),
        maxLines: 1,
      )..layout();
      final measured = painter.width;
      painter.dispose();
      return measured;
    }

    final unread = open.unread;
    final touch = AppTouchTargets.of(context);
    final room = width - measure(name, AppText.label) - AppSpacing.s4;
    const chevronWidth = AppSpacing.s4 + AppSizes.icon16;
    final counts = unread > 0
        ? ['$unread more unread', '$unread unread']
        : <String?>[null];
    final options = [
      (chevron: open.more, count: counts.first),
      if (!touch) (chevron: false, count: counts.first),
      for (final count in counts.skip(1)) (chevron: open.more, count: count),
    ];
    double widthOf(({bool chevron, String? count}) o) =>
        (o.chevron ? chevronWidth : 0) +
        switch (o.count) {
          final count? => measure(count, AppText.micro),
          null => -AppSpacing.s4,
        };
    return options.firstWhere(
      (o) => widthOf(o) <= room,
      orElse: () =>
          (chevron: open.more && touch, count: unread > 0 ? '+$unread' : null),
    );
  }

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final touch = AppTouchTargets.of(context);
    final unread = open.unread;
    // No `header: true`, or the web engine drops the button role.
    return Semantics(
      container: true,
      button: true,
      label: unread > 0 ? '$name, $unread more unread' : name,
      hint: 'Show all',
      excludeSemantics: true,
      onTap: open.onOpen,
      // Its own material, or the rail's fill paints over the hover.
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          onTap: open.onOpen,
          hoverColor: tokens.surfaceRaised,
          borderRadius: BorderRadius.circular(AppRadii.control),
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: AppSizes.rowPointer),
            child: Align(
              alignment: touch ? Alignment.bottomLeft : Alignment.centerLeft,
              heightFactor: touch ? null : 1,
              child: Padding(
                padding: EdgeInsets.only(
                  left: AppSpacing.s8,
                  bottom: touch ? AppSpacing.s8 : 0,
                ),
                child: LayoutBuilder(
                  builder: (context, box) => _content(context, box.maxWidth),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
