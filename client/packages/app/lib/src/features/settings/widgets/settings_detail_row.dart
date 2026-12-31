// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Rows for a settings card that carry an icon tile and a second line:
/// the design's `.row` with a `.lead` tile, `.lab` and `.dm`.
library;

import 'package:flutter/material.dart';
import 'package:slimm_design_system/design_system.dart';

import 'settings_section_header.dart';
import 'settings_search.dart';

/// The 32px sunken rounded square a row's glyph sits on.
class SettingsIconTile extends StatelessWidget {
  const SettingsIconTile(this.icon, {super.key});

  final IconData icon;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    return ExcludeSemantics(
      child: Container(
        width: AppSizes.icon32,
        height: AppSizes.icon32,
        decoration: BoxDecoration(
          color: tokens.surfaceBase,
          borderRadius: BorderRadius.circular(AppRadii.control),
        ),
        child: Icon(icon, size: 18, color: tokens.textSecondary),
      ),
    );
  }
}

/// A [SettingsIconTile] for a third-party service, in its own mark.
class SettingsBrandTile extends StatelessWidget {
  const SettingsBrandTile(this.service, {super.key});

  final BrandService service;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    return Container(
      width: AppSizes.icon32,
      height: AppSizes.icon32,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: tokens.surfaceBase,
        borderRadius: BorderRadius.circular(AppRadii.control),
      ),
      child: BrandLogo(
        service,
        key: ValueKey('brand-${service.asset}'),
        size: AppSizes.icon20,
      ),
    );
  }
}

/// The narrowest row, at text scale 1, that keeps one labelled button beside its words.
const double _labelledTrailingFrom = 280;

/// A card row: tile, title with an optional badge, one detail line, trailing.
class SettingsDetailRow extends StatelessWidget {
  const SettingsDetailRow({
    super.key,
    required this.title,
    this.icon,
    this.leading,
    this.badge,
    this.detail,
    this.monoDetail = false,
    this.trailing,
    this.dimmed = false,
    this.meta,
    this.onTap,
    this.onTapSemanticLabel,
    this.error,
    this.onErrorDismiss,
    this.stackTrailingWhenNarrow = false,
    this.stackBelowWidth = 520,
    this.trailingPadsItself = false,
    this.detailMaxLines,
    this.below,
  });

  /// A last line under the text, for a value with no room beside it.
  final Widget? below;

  /// Caps [detail] at this many lines, ellipsized; null lets it wrap.
  final int? detailMaxLines;

  final String title;
  final IconData? icon;

  /// Replaces the [icon] tile, e.g. with a picture.
  final Widget? leading;
  final Widget? badge;
  final String? detail;

  /// Machine-ish detail (versions, ids) reads in the mono face.
  final bool monoDetail;
  final Widget? trailing;

  /// Fades only the icon: the text and trailing control stay at full contrast.
  final bool dimmed;

  Widget _dim(Widget tile) =>
      dimmed ? Opacity(opacity: 0.5, child: tile) : tile;

  /// A mono lead-in on the detail line (a version, an id), before [detail].
  final String? meta;

  /// Makes the whole row a button, e.g. into the thing it names.
  final VoidCallback? onTap;
  final String? onTapSemanticLabel;

  /// A failed action on this row, shown persistently under it.
  final String? error;
  final VoidCallback? onErrorDismiss;

  /// Drops a wide [trailing] (several buttons) under the text on a narrow card.
  final bool stackTrailingWhenNarrow;

  /// The row width under which a stacked trailing moves under the text; more buttons need more, and so does larger text.
  final double stackBelowWidth;

  /// Drops the end inset for a kebab, whose hit area already holds its glyph off the edge.
  final bool trailingPadsItself;

  Widget? _detailLine(AppTokens tokens) {
    final style = AppText.caption.copyWith(
      color: tokens.textSecondary,
      fontFamily: monoDetail ? AppFonts.mono : null,
    );
    if (meta == null) {
      if (detail == null) return null;
      return Text(
        detail!,
        style: style,
        maxLines: detailMaxLines,
        overflow: detailMaxLines == null ? null : TextOverflow.ellipsis,
      );
    }
    return Wrap(
      spacing: AppSpacing.s8,
      children: [
        Text(meta!, style: style.copyWith(fontFamily: AppFonts.mono)),
        if (detail != null) Text(detail!, style: style),
      ],
    );
  }

  @override
  Widget build(BuildContext context) =>
      SettingsHighlightTarget(label: title, child: _content(context));

  Widget _content(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final metrics = SettingsRowMetrics.of(context);
    final detailLine = _detailLine(tokens);
    // A row that is one button is named by its label; only its badge is said besides.
    Widget unsaid(Widget part) =>
        onTap == null ? part : ExcludeSemantics(child: part);
    final uiSize = AppText.ui.fontSize!;
    final textFactor = MediaQuery.textScalerOf(context).scale(uiSize) / uiSize;
    final text = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      spacing: 2,
      children: [
        Wrap(
          spacing: AppSpacing.s8,
          runSpacing: 2,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            unsaid(
              Text(
                title,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: AppText.ui.copyWith(color: tokens.textPrimary),
              ),
            ),
            ?badge,
          ],
        ),
        if (detailLine != null) unsaid(detailLine),
        ?below,
      ],
    );
    final trailing = switch (this.trailing) {
      final trailing? => unsaid(trailing),
      null => null,
    };
    Widget row = ConstrainedBox(
      constraints: BoxConstraints(minHeight: metrics.minHeight),
      child: Padding(
        padding: EdgeInsetsDirectional.fromSTEB(
          metrics.inset,
          metrics.vertical + 2,
          trailingPadsItself ? 0 : metrics.inset,
          metrics.vertical + 2,
        ),
        child: LayoutBuilder(
          builder: (context, constraints) {
            // A labelled button would leave the words a column a few letters wide.
            final from = stackTrailingWhenNarrow
                ? stackBelowWidth
                : this.trailing is AppButton
                ? _labelledTrailingFrom
                : 0;
            final stacked =
                trailing != null && constraints.maxWidth < from * textFactor;
            final lead = Row(
              spacing: 14,
              children: [
                if (leading != null)
                  unsaid(_dim(leading!))
                else if (icon != null)
                  _dim(SettingsIconTile(icon!)),
                Expanded(child: text),
                if (!stacked) ?trailing,
              ],
            );
            if (!stacked) return lead;
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              spacing: AppSpacing.s8,
              children: [
                lead,
                Padding(
                  padding: EdgeInsets.only(
                    left: icon != null || leading != null
                        ? AppSizes.icon32 + 14
                        : 0,
                  ),
                  child: trailing,
                ),
              ],
            );
          },
        ),
      ),
    );
    if (onTap != null) {
      // Without it a page with no other plain row becomes one button.
      row = Semantics(
        container: true,
        button: true,
        label: onTapSemanticLabel ?? title,
        child: InkWell(onTap: onTap, child: row),
      );
    }
    if (error == null) return row;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        row,
        Padding(
          padding: EdgeInsets.fromLTRB(
            metrics.inset,
            0,
            metrics.inset,
            AppSpacing.s12,
          ),
          child: AppErrorState(message: error!, onDismiss: onErrorDismiss),
        ),
      ],
    );
  }
}

/// A row that is a sentence with its action beside it.
class SettingsActionRow extends StatelessWidget {
  const SettingsActionRow({
    super.key,
    required this.message,
    required this.action,
  });

  final String message;
  final Widget action;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final metrics = SettingsRowMetrics.of(context);
    return ConstrainedBox(
      constraints: BoxConstraints(minHeight: metrics.minHeight),
      child: Padding(
        padding: EdgeInsets.symmetric(
          horizontal: metrics.inset,
          vertical: metrics.vertical + 2,
        ),
        child: LayoutBuilder(
          builder: (context, box) {
            final text = Text(
              message,
              style: AppText.caption.copyWith(color: tokens.textPrimary),
            );
            final size = AppText.caption.fontSize!;
            final factor = MediaQuery.textScalerOf(context).scale(size) / size;
            if (box.maxWidth >= _labelledTrailingFrom * factor) {
              return Row(
                spacing: 14,
                children: [
                  Expanded(child: text),
                  action,
                ],
              );
            }
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              spacing: AppSpacing.s8,
              children: [text, action],
            );
          },
        ),
      ),
    );
  }
}

/// The mono uppercase label that names a group of rows inside a card.
class SettingsGroupLabelRow extends StatelessWidget {
  const SettingsGroupLabelRow(this.label, {super.key});

  final String label;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        AppCardRowScope.inset,
        12,
        AppCardRowScope.inset,
        6,
      ),
      child: Text(
        label.toUpperCase(),
        style: AppText.micro.copyWith(
          color: tokens.textSecondary,
          fontFamily: AppFonts.mono,
          letterSpacing: AppText.micro.fontSize! * 0.06,
        ),
      ),
    );
  }
}
