// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A settings row that states its current value and, to change it, drops a
/// dropdown down from the row on desktop or lifts a sheet on a phone.
library;

import 'package:flutter/material.dart';
import 'package:slimm_design_system/design_system.dart';

import 'settings_choice_picker.dart';
import 'settings_detail_row.dart';
import 'settings_section_header.dart';
import 'settings_search.dart';

/// One choice offered by a [SettingsSelectRow].
class SettingsChoice<T> {
  const SettingsChoice({
    required this.value,
    required this.label,
    this.leading,
    this.disabledReason,
    this.isDefault = false,
  });

  final T value;
  final String label;

  /// Carries the "Default" mark; picking it reports a change even while selected.
  final bool isDefault;

  /// A small mark shown before the label and beside the current value.
  final Widget? leading;

  /// Honoured by [SettingsSegmentedRow] only: shows the choice but not choosable, with this said on hover.
  final String? disabledReason;
}

/// Replaces a row of segmented cards for settings with more than about three
/// options. Four cards on a phone wrap their labels mid-word, and the value a
/// setting currently holds is what a reader is looking for anyway.
class SettingsSelectRow<T> extends StatelessWidget {
  const SettingsSelectRow({
    super.key,
    required this.label,
    required this.value,
    required this.choices,
    required this.onChanged,
    this.sheetTitle,
    this.description,
    this.unknownLabel = 'Unknown',
    this.sub = false,
    this.errorText,
    this.trailingAction,
    this.leading,
  });

  final String label;

  /// The row's icon, where its neighbours carry one; not for [sub] rows.
  final Widget? leading;

  /// A small action for the chosen value (a test button), before it.
  final Widget? trailingAction;

  /// Null means "no choice known yet", not any of [choices]: a caller with
  /// nothing to read the current value back from must be able to say so
  /// rather than being forced to assert one of the real choices in its place.
  /// A value that matches none of [choices] reads as [unknownLabel] too.
  final T? value;
  final List<SettingsChoice<T>> choices;
  final ValueChanged<T> onChanged;

  /// Defaults to [label]; set it where the row's label is too terse to head a
  /// sheet on its own.
  final String? sheetTitle;

  /// A line under the label saying what the setting governs. It never goes
  /// inside the open dropdown or sheet.
  final String? description;

  /// Shown in place of a choice's label when [value] is null or matches no
  /// choice. Must never be a real choice's own label, or "not known" reads as
  /// that choice.
  final String unknownLabel;

  /// Renders as an indented sub-row of the row above, not a row of its own.
  final bool sub;

  /// A problem with the current choice, shown in red under the row.
  final String? errorText;

  SettingsChoice<T>? get _currentChoice {
    final current = value;
    if (current == null) return null;
    return choices.where((c) => c.value == current).firstOrNull;
  }

  String get _currentLabel => _currentChoice?.label ?? unknownLabel;

  bool get _currentIsDefault => _currentChoice?.isDefault ?? false;

  String get _semanticLabel =>
      '$label, currently ${defaultChoiceSemantics(_currentLabel, isDefault: _currentIsDefault)}';

  /// Opens the picker standalone, for a caller that wants this row's picker
  /// without its [AppListRow] presentation: [JoinPolicyRow] renders as a
  /// [ListTile] to match its neighbours. On desktop the choices drop down
  /// anchored to [context]'s box, and a phone gets a sheet, where there is no
  /// pointer to dismiss a dropdown by clicking away. [fromStart] hangs it under
  /// a button instead, growing toward the window's middle.
  static Future<T?> pick<T>(
    BuildContext context, {
    required String title,
    required T? value,
    required List<SettingsChoice<T>> choices,
    bool fromStart = false,
  }) {
    if (MediaQuery.sizeOf(context).width >= kCompactWidth) {
      return _pickDropdown<T>(
        context,
        value: value,
        choices: choices,
        fromStart: fromStart,
      );
    }
    if (choicesNeedSearch(choices.length)) {
      return showSearchableChoiceSheet<T>(
        context,
        title: title,
        value: value,
        choices: choices,
      );
    }
    return showAppSheet<T>(
      context,
      bare: true,
      builder: (sheetContext) => SafeArea(
        top: false,
        child: AppSheetMenu(
          children: [
            AppMenuLabel(title),
            for (final choice in choices)
              AppMenuItem(
                label: choice.label,
                leadingWidget: choice.leading,
                isDefault: choice.isDefault,
                selected: choice.value == value,
                onTap: () => Navigator.of(sheetContext).pop(choice.value),
              ),
          ],
        ),
      ),
    );
  }

  static Future<T?> _pickDropdown<T>(
    BuildContext context, {
    required T? value,
    required List<SettingsChoice<T>> choices,
    required bool fromStart,
  }) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final anchor = context.findRenderObject()! as RenderBox;
    final overlay =
        Navigator.of(context).overlay!.context.findRenderObject()! as RenderBox;
    final start = anchor.localToGlobal(
      anchor.size.bottomLeft(Offset.zero),
      ancestor: overlay,
    );
    final end = anchor.localToGlobal(
      anchor.size.bottomRight(Offset.zero),
      ancestor: overlay,
    );
    // A row's menu right-aligns to its value side; a button's hangs from whichever of its edges keeps it on screen.
    final edge = fromStart
        ? Rect.fromLTRB(start.dx, end.dy + 4, end.dx, end.dy + 4)
        : Rect.fromLTWH(end.dx, end.dy + 4, 0, 0);
    final position = RelativeRect.fromRect(edge, Offset.zero & overlay.size);
    if (choicesNeedSearch(choices.length)) {
      return showSearchableChoiceMenu<T>(
        context,
        position: position,
        value: value,
        choices: choices,
      );
    }
    return showMenu<T>(
      context: context,
      popUpAnimationStyle: AppMotion.popup(context),
      position: position,
      color: tokens.surfaceRaised,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppRadii.card),
        side: BorderSide(color: tokens.borderStrong),
      ),
      constraints: const BoxConstraints(minWidth: 200, maxWidth: 300),
      items: [
        for (final choice in choices)
          PopupMenuItem<T>(
            value: choice.value,
            child: _DropdownItem(
              label: choice.label,
              leading: choice.leading,
              isDefault: choice.isDefault,
              selected: choice.value == value,
            ),
          ),
      ],
    );
  }

  Future<void> _open(BuildContext context) async {
    final chosen = await pick<T>(
      context,
      title: sheetTitle ?? label,
      value: value,
      choices: choices,
    );
    if (chosen == null) return;
    // The marked choice clears an own value that only happens to equal the default.
    final marked = choices.any((c) => c.value == chosen && c.isDefault);
    if (chosen != value || marked) onChanged(chosen);
  }

  @override
  Widget build(BuildContext context) => SettingsHighlightTarget(
    label: label,
    child: _withError(context, _content(context)),
  );

  Widget _withError(BuildContext context, Widget row) {
    final error = errorText;
    if (error == null) return row;
    final tokens = Theme.of(context).extension<AppTokens>()!;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        row,
        Padding(
          padding: const EdgeInsets.fromLTRB(
            AppCardRowScope.inset,
            0,
            AppCardRowScope.inset,
            AppSpacing.s12,
          ),
          child: Semantics(
            liveRegion: true,
            child: Text(
              error,
              style: AppText.caption.copyWith(color: tokens.dangerText),
            ),
          ),
        ),
      ],
    );
  }

  Widget _currentText(Color color) => ExcludeSemantics(
    child: AppDefaultMarked(
      isDefault: _currentIsDefault,
      name: Text(
        _currentLabel,
        overflow: TextOverflow.ellipsis,
        style: AppText.ui.copyWith(color: color),
      ),
    ),
  );

  /// The most of the row a long value may take, so the label keeps its place.
  static const _valueShare = 0.55;

  Widget _content(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final desktop = MediaQuery.sizeOf(context).width >= kCompactWidth;
    final chevron = Icon(
      desktop ? AppIcons.chevronDown : AppIcons.chevronRight,
      size: AppSizes.icon16,
      color: tokens.textSecondary,
    );
    // AppListRow gives a trailing no bound, so the value is capped at the row's own width, not the window's.
    return LayoutBuilder(
      builder: (context, box) {
        final stacked =
            !desktop &&
            description == null &&
            trailingAction == null &&
            !_fitsOneLine(context, box.maxWidth);
        if (sub) return _subRow(context, chevron, stacked: stacked);
        return stacked
            ? _stackedRow(context, chevron, box.maxWidth)
            : _valueRow(context, chevron, box.maxWidth);
      },
    );
  }

  double _textWidth(BuildContext context, String text, TextStyle style) {
    final painter = TextPainter(
      text: TextSpan(
        text: text,
        style: DefaultTextStyle.of(context).style.merge(style),
      ),
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
      maxLines: 1,
    )..layout();
    final width = painter.width;
    painter.dispose();
    return width;
  }

  double get _leadingWidth =>
      leading == null ? 0 : AppSizes.icon20 + AppSpacing.s8;

  /// Whether the whole label and value share a line of [rowWidth], so a phone cuts neither off.
  bool _fitsOneLine(BuildContext context, double rowWidth) {
    final value =
        _textWidth(context, _currentLabel, AppText.ui) +
        AppSizes.icon16 +
        AppSpacing.s8 +
        (_currentChoice?.leading == null ? 0 : AppSizes.icon20 + AppSpacing.s8);
    if (sub) {
      final room = rowWidth - SettingsSubRow.indent - AppSpacing.s16;
      final label = _textWidth(context, this.label, AppText.caption);
      return value <= room * SettingsSubRow.trailingShare &&
          label + 10 + value <= room;
    }
    final room = rowWidth - 2 * AppCardRowScope.inset - _leadingWidth;
    return value + AppSpacing.s8 + _textWidth(context, label, AppText.ui) <=
        room;
  }

  /// The label over the whole value, with the chevron at the row's end; a
  /// label too long for one line of its own wraps instead of being cut.
  Widget _stackedRow(BuildContext context, Widget chevron, double rowWidth) {
    final room =
        rowWidth -
        2 * AppCardRowScope.inset -
        _leadingWidth -
        AppSizes.icon16 -
        AppSpacing.s8;
    if (_textWidth(context, label, AppText.ui) > room) {
      return SettingsDetailRow(
        title: label,
        leading: leading,
        detail: _currentLabel,
        trailing: chevron,
        onTap: () => _open(context),
        onTapSemanticLabel: _semanticLabel,
      );
    }
    final tokens = Theme.of(context).extension<AppTokens>()!;
    return AppListRow(
      label: label,
      leading: leading,
      semanticLabel: _semanticLabel,
      height: AppListRow.heightFor(context, hasSubtitle: true) + AppSpacing.s8,
      // Quieter than the label it now sits under, as a row's second line always is.
      detail: _valueWithMark(tokens.textSecondary),
      trailing: chevron,
      onTap: () => _open(context),
    );
  }

  Widget _valueWithMark(Color color) => Row(
    mainAxisSize: MainAxisSize.min,
    spacing: AppSpacing.s8,
    children: [
      ?_currentChoice?.leading,
      // The row's label already says it, after "currently".
      Flexible(child: _currentText(color)),
    ],
  );

  Widget _subRow(
    BuildContext context,
    Widget chevron, {
    required bool stacked,
  }) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    return SettingsSubRow(
      label: label,
      semanticLabel: _semanticLabel,
      stackTrailing: stacked,
      trailing: Row(
        mainAxisSize: stacked ? MainAxisSize.max : MainAxisSize.min,
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        spacing: AppSpacing.s8,
        children: [
          Flexible(child: _valueWithMark(tokens.textPrimary)),
          chevron,
        ],
      ),
      onTap: () => _open(context),
    );
  }

  Widget _valueRow(BuildContext context, Widget chevron, double rowWidth) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    // On a phone a value over the share is known to fit beside its label.
    final phone = MediaQuery.sizeOf(context).width < kCompactWidth;
    final share = phone && trailingAction == null && description == null
        ? 1.0
        : _valueShare;
    final value = ConstrainedBox(
      constraints: BoxConstraints(maxWidth: rowWidth * share),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        spacing: 6,
        children: [
          if (_currentChoice?.leading != null) _currentChoice!.leading!,
          // The row's label already says it, after "currently".
          Flexible(child: _currentText(tokens.textPrimary)),
          // Down on desktop for a dropdown, right on a phone for a sheet.
          chevron,
        ],
      ),
    );
    final semanticLabel = _semanticLabel;
    final action = trailingAction;
    final trailing = action == null
        ? value
        : Row(
            mainAxisSize: MainAxisSize.min,
            spacing: AppSpacing.s4,
            children: [action, value],
          );
    // A description wraps; AppListRow keeps one fixed-height line and cut it off.
    if (description != null) {
      return SettingsDetailRow(
        title: label,
        detail: description,
        trailing: trailing,
        onTap: () => _open(context),
        onTapSemanticLabel: semanticLabel,
      );
    }
    return AppListRow(
      label: label,
      leading: leading,
      semanticLabel: semanticLabel,
      trailing: trailing,
      onTap: () => _open(context),
    );
  }
}

/// One value in [SettingsSelectRow]'s desktop dropdown: a leading check on the
/// current choice, aligned so the labels line up whether ticked or not.
class _DropdownItem extends StatelessWidget {
  const _DropdownItem({
    required this.label,
    required this.selected,
    required this.isDefault,
    this.leading,
  });

  final String label;
  final Widget? leading;
  final bool selected;
  final bool isDefault;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    return Row(
      children: [
        SizedBox(
          width: AppSizes.icon16 + AppSpacing.s8,
          child: selected
              ? Icon(
                  AppIcons.check,
                  size: AppSizes.icon16,
                  color: tokens.textPrimary,
                )
              : null,
        ),
        if (leading != null) ...[
          leading!,
          const SizedBox(width: AppSpacing.s8),
        ],
        Expanded(
          child: Semantics(
            label: defaultChoiceSemantics(label, isDefault: isDefault),
            excludeSemantics: true,
            child: AppDefaultMarked(
              isDefault: isDefault,
              name: Text(
                label,
                style: AppText.body.copyWith(color: tokens.textPrimary),
              ),
            ),
          ),
        ),
      ],
    );
  }
}
