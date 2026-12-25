// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A "choose one of these" sheet: a heading, an optional one-line caption,
/// then a row per item. `camera_source_sheet.dart` and
/// `screen_source_sheet.dart` were near-byte-identical copies of this shape,
/// differing only in heading text, icon and whether a caption was present;
/// this is the one implementation both now build on, the same collapsing
/// `member_roles_sheet.dart`'s own doc comment already flagged as owed
/// elsewhere in this codebase.
library;

import 'package:flutter/material.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../../widgets/anchored_popover_or_sheet.dart';

/// Renders [items] as a column of [AppListRow]s under [title], returning
/// whichever one the caller taps through [Navigator.pop]. [caption], when
/// given, sits between the title and the rows as a one-line explanation.
class DeviceChoiceSheet<T> extends StatelessWidget {
  const DeviceChoiceSheet({
    super.key,
    required this.title,
    this.caption,
    required this.icon,
    this.iconOf,
    this.pictureOf,
    required this.items,
    required this.labelOf,
    this.isSelected,
  });

  final String title;
  final String? caption;
  final IconData icon;
  final IconData Function(T item)? iconOf;

  /// Draws the item in place of its icon, given that icon to stand in until there is a picture.
  final Widget Function(T item, Widget icon)? pictureOf;
  final List<T> items;
  final String Function(T item) labelOf;

  /// Marks one row as the one already in effect - a screen already being
  /// shared, reopened to switch to another. Null (every existing caller)
  /// marks nothing, the same shape [caption] already uses for "no opinion".
  final bool Function(T item)? isSelected;

  Widget _leading(T item, Widget icon) => pictureOf?.call(item, icon) ?? icon;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    return SafeArea(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          AppSheetHeader(
            title,
            caption: caption,
            padding: const EdgeInsets.fromLTRB(
              AppSpacing.s16,
              0,
              AppSpacing.s16,
              AppSpacing.s12,
            ),
          ),
          for (final item in items)
            AppListRow(
              label: labelOf(item),
              leading: _leading(
                item,
                Icon(
                  iconOf?.call(item) ?? icon,
                  size: AppSizes.icon16,
                  color: tokens.textSecondary,
                ),
              ),
              selected: isSelected?.call(item) ?? false,
              onTap: () => Navigator.of(context).pop(item),
            ),
          const SizedBox(height: AppSpacing.s8),
        ],
      ),
    );
  }
}

/// Asks which of [items] to use: a sheet on a phone, a dropdown beside the
/// control on a wide window, so a camera or screen pick matches the caret
/// menus beside it. The sources carry only a name, so nothing needs the room
/// of a dialog.
Future<T?> showDeviceChoice<T>(
  BuildContext context, {
  required String title,
  String? caption,
  required IconData icon,
  IconData Function(T item)? iconOf,
  Widget Function(T item, Widget icon)? pictureOf,
  required List<T> items,
  required String Function(T item) labelOf,
  bool Function(T item)? isSelected,
  Rect? anchorRect,
}) {
  return showAnchoredPopoverOrSheet<T>(
    context,
    anchorRect: anchorRect,
    sheetScrolls: true,
    sheetBuilder: (_) => DeviceChoiceSheet<T>(
      title: title,
      caption: caption,
      icon: icon,
      iconOf: iconOf,
      pictureOf: pictureOf,
      items: items,
      labelOf: labelOf,
      isSelected: isSelected,
    ),
    popoverBuilder: (context) => AppMenu(
      width: 280,
      maxHeight: 360,
      children: [
        AppMenuLabel(title),
        for (final item in items)
          _fullLabelTooltip(
            labelOf(item),
            AppMenuItem(
              label: labelOf(item),
              leading: iconOf?.call(item) ?? icon,
              leadingWidget: pictureOf?.call(
                item,
                _MenuIcon(iconOf?.call(item) ?? icon),
              ),
              selected: isSelected?.call(item) ?? false,
              onTap: () => Navigator.of(context).pop(item),
            ),
          ),
        if (caption case final caption?) AppMenuFootnote(caption),
      ],
    ),
  );
}

class _MenuIcon extends StatelessWidget {
  const _MenuIcon(this.icon);

  final IconData icon;

  @override
  Widget build(BuildContext context) => Icon(
    icon,
    size: AppSizes.icon16,
    color: Theme.of(context).extension<AppTokens>()!.textSecondary,
  );
}

/// The dropdown is 280 wide, so a long window title is cut; hover shows all of it.
Widget _fullLabelTooltip(String label, Widget row) =>
    label.length > kDeviceChoiceTruncatesAt
    ? Tooltip(message: label, child: row)
    : row;

const kDeviceChoiceTruncatesAt = 26;
