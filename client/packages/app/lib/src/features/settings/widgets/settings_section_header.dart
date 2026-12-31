// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The container vocabulary every settings screen is built from: a section is
/// a [SettingsSectionHeader] above a [SettingsSectionCard] of edge-to-edge
/// rows. See docs/decisions/0013-settings-container-system.md.
library;

import 'package:flutter/material.dart';
import 'package:slimm_design_system/design_system.dart';

import 'settings_hairline.dart';
import 'settings_search.dart';

/// The default space above a section's title.
const double kSettingsSectionTopGap = 28;

/// Above a tab's first card when it has no title: close to the tabs, as a
/// search field in its place is.
const double kSettingsFirstCardGap = AppSpacing.s16;

/// Above the first title of a pane that scrolls itself, which the frame has
/// already moved [kSettingsFirstCardGap] down.
const double kSettingsFirstTitleGap =
    kSettingsSectionTopGap - kSettingsFirstCardGap;

/// For a pane of many short cards, like Profile.
const double kDenseSectionTopGap = 18;

/// A section's title and optional one-line description, above its card.
class SettingsSectionHeader extends StatelessWidget {
  const SettingsSectionHeader(
    this.title, {
    super.key,
    this.description,
    this.topGap = kSettingsSectionTopGap,
  });

  final String title;
  final String? description;

  /// Space above the title; a pane that stacks many cards tightens it.
  final double topGap;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    return Padding(
      padding: EdgeInsets.only(top: topGap, bottom: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Semantics(
            header: true,
            child: Text(
              title,
              style: AppText.ui.copyWith(
                color: tokens.textPrimary,
                fontWeight: AppWeights.semi,
              ),
            ),
          ),
          if (description != null) ...[
            const SizedBox(height: 2),
            Text(
              description!,
              style: AppText.caption.copyWith(color: tokens.textSecondary),
            ),
          ],
        ],
      ),
    );
  }
}

/// A group of related settings: rows edge to edge on the raised surface, with
/// a full-width hairline between every child. Rows inside take the card's
/// metrics from [AppCardRowScope]; non-row content goes in a
/// [SettingsCardBlock].
class SettingsSectionCard extends StatelessWidget {
  const SettingsSectionCard({
    super.key,
    this.title,
    this.description,
    this.trailing,
    this.topGap = kSettingsSectionTopGap,
    required this.children,
  });

  /// See [SettingsSectionHeader.topGap].
  final double topGap;

  /// Null when the pane holds only this group and its heading already names it.
  final String? title;
  final String? description;

  /// Beside the title, for a section-level action (a refresh button).
  final Widget? trailing;

  final List<Widget> children;

  @override
  Widget build(BuildContext context) =>
      SettingsHighlightTarget(label: title, child: _content(context));

  Widget _content(BuildContext context) {
    // A description with no title had nowhere to render and no test caught it; this catches it instead.
    assert(
      title != null || description == null,
      'SettingsSectionCard.description needs a title to render under',
    );
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final header = title == null
        ? SizedBox(height: topGap)
        : SettingsSectionHeader(
            title!,
            description: description,
            topGap: topGap,
          );
    final radius = BorderRadius.circular(AppRadii.card);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (trailing == null)
          header
        else
          Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Expanded(child: header),
              Padding(
                // Both put a button's middle level with the title's.
                padding: EdgeInsets.only(
                  bottom: AppTouchTargets.of(context) ? 0 : 6,
                ),
                child: trailing,
              ),
            ],
          ),
        DecoratedBox(
          decoration: BoxDecoration(
            color: tokens.surfaceRaised,
            borderRadius: radius,
          ),
          child: DecoratedBox(
            // In front, so a child that fills its own background (a banner) cannot cover it.
            position: DecorationPosition.foreground,
            decoration: BoxDecoration(
              border: Border.all(color: tokens.borderSubtle),
              borderRadius: radius,
            ),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(AppRadii.card - 1),
              // A ListTile or InkWell row paints its ink on the nearest Material.
              child: Material(
                type: MaterialType.transparency,
                child: AppRaisedSurfaceScope(
                  child: AppStrongLabelScope(
                    child: AppCardRowScope(
                      child: SettingsRowGroup(children: children),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

/// Non-row content inside a [SettingsSectionCard] (form fields, a preview),
/// inset by the card's own 16 on every side.
class SettingsCardBlock extends StatelessWidget {
  const SettingsCardBlock({
    super.key,
    required this.children,
    this.gap = AppSpacing.s16,
  });

  final List<Widget> children;
  final double gap;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.all(AppSpacing.s16),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      spacing: gap,
      children: children,
    ),
  );
}

/// A setting that belongs to the row above it (the key under push to talk,
/// the days under a schedule): indented, shorter, on a slightly deeper tint.
class SettingsSubRow extends StatelessWidget {
  const SettingsSubRow({
    super.key,
    required this.label,
    this.leading,
    this.trailing,
    this.onTap,
    this.semanticLabel,
    this.stackTrailing = false,
    this.indented = true,
    this.indentBy = indent,
  });

  final String label;
  final Widget? leading;
  final Widget? trailing;
  final VoidCallback? onTap;
  final String? semanticLabel;

  /// The most of the row [trailing] may take beside the label.
  static const trailingShare = 0.62;

  /// How far an [indented] row's label sits from the card's edge.
  static const double indent = 32;

  /// Under a [SettingsDetailRow], whose words start past its 32px tile.
  static const double underTile = AppCardRowScope.inset + AppSizes.icon32 + 14;

  /// Where an [indented] row's label starts.
  final double indentBy;

  /// False for a note under a control that has no label of its own, so it shares the card's 16dp edge.
  final bool indented;

  /// Puts [trailing] on its own line under the label, at the full row width.
  final bool stackTrailing;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final row = Container(
      constraints: const BoxConstraints(minHeight: 44),
      padding: EdgeInsets.fromLTRB(
        indented ? indentBy : AppSpacing.s16,
        6,
        AppSpacing.s16,
        6,
      ),
      color: Color.lerp(tokens.surfaceBase, tokens.surfaceRaised, 0.5),
      child: stackTrailing && trailing != null
          ? Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  label,
                  style: AppText.caption.copyWith(color: tokens.textSecondary),
                ),
                trailing!,
              ],
            )
          : LayoutBuilder(
              builder: (context, box) => Row(
                spacing: 10,
                children: [
                  if (leading != null) leading!,
                  Expanded(
                    child: Text(
                      label,
                      style: AppText.caption.copyWith(
                        color: tokens.textSecondary,
                      ),
                    ),
                  ),
                  // Capped, so a long value ellipsizes instead of overflowing the row.
                  if (trailing != null)
                    ConstrainedBox(
                      constraints: BoxConstraints(
                        maxWidth: box.maxWidth * trailingShare,
                      ),
                      child: trailing,
                    ),
                ],
              ),
            ),
    );
    if (onTap == null) return row;
    return Semantics(
      container: true,
      button: true,
      label: semanticLabel ?? label,
      child: InkWell(
        onTap: onTap,
        child: ExcludeSemantics(child: row),
      ),
    );
  }
}

/// The padding and least height a settings row takes: the card's metrics
/// inside a [SettingsSectionCard], the list metrics anywhere else.
class SettingsRowMetrics {
  const SettingsRowMetrics._(this.minHeight, this.inset, this.vertical);

  factory SettingsRowMetrics.of(BuildContext context) =>
      AppCardRowScope.of(context)
      ? const SettingsRowMetrics._(
          AppCardRowScope.minHeight,
          AppCardRowScope.inset,
          AppSpacing.s8,
        )
      : SettingsRowMetrics._(
          AppListRow.heightFor(context),
          AppSpacing.s8,
          AppSpacing.s4,
        );

  final double minHeight;
  final double inset;
  final double vertical;
}
