// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The audit log's search field, filters and chosen-filter chips. Desktop gets one dropdown per
/// filter (rule 2 of desktop-vs-mobile), a phone one button opening a sheet (rule 4).
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../../../widgets/removable_filter_chip.dart';
import '../../providers/admin_audit_choices.dart';
import '../../providers/admin_audit_filter.dart';
import '../../providers/admin_audit_log_controller.dart';
import '../../providers/admin_audit_wording.dart';
import '../settings_select_row.dart';
import 'audit_log_filter_pickers.dart';
import 'audit_log_filter_sheet.dart';

/// Typing pauses this long before the server is asked.
const Duration auditSearchPause = Duration(milliseconds: 300);

/// The search and the four filter buttons share a row from this width.
const double _oneRowWidth = 560;

class AuditLogFilterBar extends ConsumerStatefulWidget {
  const AuditLogFilterBar({
    super.key,
    required this.initialTarget,
    required this.names,
  });

  /// The controller's key.
  final String? initialTarget;
  final AuditNames names;

  @override
  ConsumerState<AuditLogFilterBar> createState() => _AuditLogFilterBarState();
}

class _AuditLogFilterBarState extends ConsumerState<AuditLogFilterBar> {
  late final _search = TextEditingController(text: _filter.query);
  Timer? _typing;

  AdminAuditLogController get _controller =>
      ref.read(adminAuditLogControllerProvider(widget.initialTarget).notifier);

  AuditFilter get _filter =>
      ref.read(adminAuditLogControllerProvider(widget.initialTarget)).filter;

  @override
  void dispose() {
    _typing?.cancel();
    _search.dispose();
    super.dispose();
  }

  /// Applies what is still being typed before [edit], so a quick press does not lose it.
  void _change(AuditFilter Function(AuditFilter current) edit) {
    if (_typing?.isActive ?? false) {
      _typing!.cancel();
      unawaited(_controller.setFilter(_filter.withQuery(_search.text)));
    }
    final next = edit(_filter);
    if (next.query.isEmpty) _search.clear();
    unawaited(_controller.setFilter(next));
  }

  void _picked(AuditPicker picker, String value) =>
      _change((current) => picker.apply(current, value));

  void _typed(String text) {
    _typing?.cancel();
    _typing = Timer(auditSearchPause, () {
      if (mounted) unawaited(_controller.setFilter(_filter.withQuery(text)));
    });
  }

  List<AuditPicker> _pickers(WidgetRef ref) {
    final state = ref.watch(
      adminAuditLogControllerProvider(widget.initialTarget),
    );
    return auditPickers(
      state.filter,
      actors: auditActorChoices(
        ref.watch(auditPeopleProvider),
        state.items,
        widget.names,
      ),
      targets: auditTargetChoices(ref, widget.names, state.items),
    );
  }

  Future<void> _openSheet() => showAppSheet<void>(
    context,
    bare: true,
    builder: (_) => AuditLogFilterSheet(pickers: _pickers, onChanged: _picked),
  );

  Future<void> _pick(BuildContext anchor, AuditPicker picker) async {
    final picked = await SettingsSelectRow.pick<String>(
      anchor,
      title: picker.name,
      value: picker.value,
      choices: picker.choices,
      fromStart: true,
    );
    if (mounted && picked != null) _picked(picker, picked);
  }

  @override
  Widget build(BuildContext context) {
    final filter = ref.watch(
      adminAuditLogControllerProvider(
        widget.initialTarget,
      ).select((s) => s.filter),
    );
    // A filter set elsewhere, such as Clear, empties the field with it.
    ref.listen(
      adminAuditLogControllerProvider(
        widget.initialTarget,
      ).select((s) => s.filter.query),
      (_, query) {
        if (query != _search.text.trim()) _search.text = query;
      },
    );
    final pickers = _pickers(ref);
    final compact = MediaQuery.sizeOf(context).width < kCompactWidth;
    final search = AppInput(
      key: const ValueKey('audit-search'),
      controller: _search,
      placeholder: 'Search the audit log',
      semanticLabel: 'Search the audit log',
      icon: const Icon(AppIcons.search, size: AppSizes.icon16),
      onChanged: _typed,
    );
    final buttons = [
      for (final picker in pickers)
        Builder(
          builder: (anchor) => AppButton(
            key: ValueKey('audit-filter-${picker.name}'),
            label: picker.name,
            semanticLabel: '${picker.name}, ${picker.chosen ?? 'not filtered'}',
            trailingIcon: AppIcons.chevronDown,
            onPressed: () => unawaited(_pick(anchor, picker)),
          ),
        ),
    ];

    return Padding(
      padding: const EdgeInsets.only(top: AppSpacing.s8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: AppSpacing.s8,
        children: [
          if (compact)
            Row(
              spacing: AppSpacing.s8,
              children: [
                Expanded(child: search),
                AppIconButton(
                  key: const ValueKey('audit-filter-button'),
                  icon: AppIcons.filter,
                  semanticLabel: 'Filters',
                  touch: true,
                  active: filter.isEmpty ? null : true,
                  onPressed: () => unawaited(_openSheet()),
                ),
              ],
            )
          else
            LayoutBuilder(
              builder: (context, box) =>
                  box.maxWidth >=
                      MediaQuery.textScalerOf(context).scale(_oneRowWidth)
                  ? Row(
                      spacing: AppSpacing.s8,
                      children: [
                        Expanded(child: search),
                        ...buttons,
                      ],
                    )
                  : Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      spacing: AppSpacing.s8,
                      children: [
                        search,
                        Wrap(
                          spacing: AppSpacing.s8,
                          runSpacing: AppSpacing.s8,
                          children: buttons,
                        ),
                      ],
                    ),
            ),
          if (!filter.isEmpty)
            _Chips(
              filter: filter,
              pickers: pickers,
              names: widget.names,
              touch: AppTouchTargets.of(context),
              onChange: _change,
            ),
        ],
      ),
    );
  }
}

class _Chips extends StatelessWidget {
  const _Chips({
    required this.filter,
    required this.pickers,
    required this.names,
    required this.touch,
    required this.onChange,
  });

  final AuditFilter filter;
  final List<AuditPicker> pickers;
  final AuditNames names;
  final bool touch;
  final void Function(AuditFilter Function(AuditFilter)) onChange;

  String _words(AuditPicker picker) =>
      picker.chosen ??
      (picker.name == 'Where'
          ? auditTargetLabel(picker.value, names)
          : names.users[picker.value] ?? picker.value);

  Widget _chip(
    String name,
    String value,
    AuditFilter Function(AuditFilter) without,
  ) => RemovableFilterChip(
    key: ValueKey('audit-chip-$name'),
    icon: AppIcons.filter,
    name: name,
    value: value,
    semanticLabel: 'Remove filter $name: $value',
    touch: touch,
    onRemove: () => onChange(without),
  );

  @override
  Widget build(BuildContext context) => Wrap(
    spacing: AppSpacing.s8,
    runSpacing: AppSpacing.s8,
    crossAxisAlignment: WrapCrossAlignment.center,
    children: [
      for (final picker in pickers)
        if (picker.value.isNotEmpty)
          _chip(picker.name, _words(picker), (f) => picker.apply(f, '')),
      if (filter.query.isNotEmpty)
        _chip('Search', filter.query, (f) => f.withQuery('')),
      AppButton(
        key: const ValueKey('audit-clear'),
        label: 'Clear',
        size: AppButtonSize.sm,
        variant: AppButtonVariant.ghost,
        touch: touch,
        onPressed: () => onChange((_) => const AuditFilter()),
      ),
    ],
  );
}
