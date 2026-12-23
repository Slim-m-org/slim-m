// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A phone's filter sheet: each filter opens in place, so no sheet stacks on another.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../providers/admin_audit_filter.dart';
import '../settings_choice_picker.dart';
import '../settings_select_row.dart';
import 'audit_log_filter_pickers.dart';

class AuditLogFilterSheet extends StatefulWidget {
  const AuditLogFilterSheet({
    super.key,
    required this.pickers,
    required this.onChanged,
  });

  /// Read inside the sheet's own build, so a pick shows at once.
  final List<AuditPicker> Function(WidgetRef ref) pickers;
  final ValueChanged<AuditFilter> onChanged;

  @override
  State<AuditLogFilterSheet> createState() => _AuditLogFilterSheetState();
}

class _AuditLogFilterSheetState extends State<AuditLogFilterSheet> {
  String? _open;

  @override
  Widget build(BuildContext context) => Consumer(
    builder: (context, ref, _) => SafeArea(
      top: false,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const AppMenuLabel('Filter the audit log'),
          for (final picker in widget.pickers(ref)) ...[
            AppListRow(
              key: ValueKey('audit-sheet-${picker.name}'),
              label: picker.name,
              touch: true,
              semanticLabel:
                  '${picker.name}, ${picker.chosen ?? 'not filtered'}',
              trailing: _Current(
                text: picker.chosen ?? picker.choices.first.label,
                open: _open == picker.name,
              ),
              onTap: () => setState(
                () => _open = _open == picker.name ? null : picker.name,
              ),
            ),
            if (_open == picker.name)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: AppSpacing.s8),
                child: _Choices(
                  picker: picker,
                  onPick: (value) {
                    setState(() => _open = null);
                    widget.onChanged(picker.apply(value));
                  },
                ),
              ),
          ],
          Padding(
            padding: const EdgeInsets.all(AppSpacing.s12),
            child: AppButton(
              label: 'Done',
              variant: AppButtonVariant.primary,
              full: true,
              onPressed: () => Navigator.of(context).pop(),
            ),
          ),
        ],
      ),
    ),
  );
}

class _Current extends StatelessWidget {
  const _Current({required this.text, required this.open});

  final String text;
  final bool open;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    return Row(
      mainAxisSize: MainAxisSize.min,
      spacing: AppSpacing.s8,
      children: [
        ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 180),
          child: ExcludeSemantics(
            child: Text(
              text,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: AppText.ui.copyWith(color: tokens.textSecondary),
            ),
          ),
        ),
        Icon(
          open ? AppIcons.chevronUp : AppIcons.chevronDown,
          size: AppSizes.icon16,
          color: tokens.textSecondary,
        ),
      ],
    );
  }
}

class _Choices extends StatelessWidget {
  const _Choices({required this.picker, required this.onPick});

  final AuditPicker picker;
  final ValueChanged<String> onPick;

  @override
  Widget build(BuildContext context) {
    final List<SettingsChoice<String>> choices = picker.choices;
    if (choicesNeedSearch(choices.length)) {
      return SearchableChoiceList<String>(
        choices: choices,
        value: picker.value,
        onPick: onPick,
      );
    }
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (final choice in choices)
          AppMenuItem(
            label: choice.label,
            selected: choice.value == picker.value,
            onTap: () => onPick(choice.value),
          ),
      ],
    );
  }
}
