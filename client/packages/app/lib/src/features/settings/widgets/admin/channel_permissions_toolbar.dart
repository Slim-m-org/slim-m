// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The strip above the permissions grid: a filter over permission names, the
/// way the role Permissions tab filters, plus a labelled control to add a
/// role or member column. Split out of `channel_permissions_grid.dart`.
library;

import 'package:flutter/material.dart';
import 'package:slimm_design_system/design_system.dart';

import 'channel_permissions_row_sizes.dart';

class PermissionsToolbar extends StatelessWidget {
  const PermissionsToolbar({
    super.key,
    required this.filter,
    required this.onFilterChanged,
    required this.onAdd,
  });

  final TextEditingController filter;
  final VoidCallback onFilterChanged;
  final VoidCallback onAdd;

  /// What a phone row takes beside the placeholder: the field's icon and padding, and the add button.
  static const double _chrome = 48 + AppSizes.rowTouch + AppSpacing.s8;

  /// The short word when the long one would end in dots on a phone.
  String _placeholder(BuildContext context, double width) {
    const full = 'Filter permissions';
    if (width >= kCompactWidth) return full;
    final fits =
        GridNameMeasure.of(context).widest([full], AppText.body) <=
        width - _chrome;
    return fits ? full : 'Filter';
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.all(AppSpacing.s12),
      child: LayoutBuilder(
        builder: (context, box) {
          final compact = box.maxWidth < kCompactWidth;
          return Row(
            children: [
              Expanded(
                child: AppInput(
                  controller: filter,
                  placeholder: _placeholder(context, box.maxWidth),
                  icon: Icon(
                    AppIcons.search,
                    size: AppSizes.icon16,
                    color: Theme.of(
                      context,
                    ).extension<AppTokens>()!.textSecondary,
                  ),
                  semanticLabel: 'Filter permissions',
                  onChanged: (_) => onFilterChanged(),
                ),
              ),
              const SizedBox(width: AppSpacing.s8),
              if (compact)
                AppIconButton(
                  icon: AppIcons.add,
                  semanticLabel: 'Add a role or member',
                  onPressed: onAdd,
                )
              else
                AppButton(
                  label: 'Add role or member',
                  icon: AppIcons.add,
                  onPressed: onAdd,
                ),
            ],
          );
        },
      ),
    );
  }
}
