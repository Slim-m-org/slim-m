// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The fields of a bot's form that are picked from and not typed in. The lists
/// open inside the form: a second surface over it would be a modal over a
/// modal (docs/design/desktop-vs-mobile.md, rule 4).
library;

import 'package:flutter/material.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart';

import '../../../widgets/labeled_field.dart';
import 'bot_form_labels.dart';
import 'bot_pick_list.dart';

/// The least height of a row that is ticked, on a phone and on a desktop.
const double _rowHeight = 48;

class BotFormChoiceField extends StatelessWidget {
  const BotFormChoiceField({
    super.key,
    required this.field,
    required this.chosen,
    required this.enabled,
    required this.onChosen,
    this.onSearch,
  });

  final api.BotFormField field;

  /// Option values, ids of people, roles and channels, or [api.botBoxTicked].
  final List<String> chosen;
  final bool enabled;
  final ValueChanged<List<String>> onChosen;

  /// See [BotPickList.onSearch].
  final ValueChanged<String>? onSearch;

  @override
  Widget build(BuildContext context) => switch (field.kind) {
    // A box has its label beside it.
    api.BotFieldKind.checkbox => _InSight(this),
    api.BotFieldKind.radio || api.BotFieldKind.checkboxes => _labelled(
      Semantics(
        container: true,
        explicitChildNodes: true,
        label: field.label,
        child: _InSight(this),
      ),
    ),
    _ => _labelled(
      BotPickList(
        label: field.label,
        kind: field.kind,
        options: field.options,
        channelKinds: field.channelKinds,
        maxValues: field.maxValues,
        prompt: field.prompt,
        chosen: chosen,
        enabled: enabled,
        onChosen: onChosen,
        onSearch: onSearch,
      ),
    ),
  };

  Widget _labelled(Widget child) => LabeledField(
    label: botFieldLabel(field),
    description: botFieldHelper(field),
    child: child,
  );
}

/// Radio buttons and checkboxes: every option in sight, a tap chooses.
class _InSight extends StatelessWidget {
  const _InSight(this.host);

  final BotFormChoiceField host;

  api.BotFormField get _field => host.field;
  bool get _isRadio => _field.kind == api.BotFieldKind.radio;

  List<api.SelectChoice> get _options =>
      _field.kind == api.BotFieldKind.checkbox
      ? [
          api.SelectChoice(
            label: botFieldLabel(_field),
            value: api.botBoxTicked,
            description: _field.description,
          ),
        ]
      : _field.options;

  void _toggle(String value) {
    final chosen = host.chosen;
    if (chosen.contains(value)) {
      // A required one of several can only be swapped for another.
      if (_isRadio && _field.required) return;
      host.onChosen([
        for (final one in chosen)
          if (one != value) one,
      ]);
    } else if (_field.maxValues == 1) {
      host.onChosen([value]);
    } else if (chosen.length < _field.maxValues) {
      host.onChosen([...chosen, value]);
    }
  }

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final isFull =
        _field.maxValues > 1 && host.chosen.length >= _field.maxValues;
    return DecoratedBox(
      decoration: BoxDecoration(
        border: Border.all(color: tokens.borderSubtle),
        borderRadius: BorderRadius.circular(AppRadii.control),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final option in _options) _row(tokens, option, isFull: isFull),
        ],
      ),
    );
  }

  Widget _row(
    AppTokens tokens,
    api.SelectChoice option, {
    required bool isFull,
  }) {
    final chosen = host.chosen.contains(option.value);
    final mark = _isRadio ? AppIcons.radioMark : AppIcons.boxMark;
    final enabled = host.enabled && (chosen || !isFull);
    final quiet = enabled || chosen ? tokens.textPrimary : tokens.textSecondary;
    return Semantics(
      container: true,
      checked: chosen,
      inMutuallyExclusiveGroup: _isRadio ? true : null,
      child: FocusableTapTarget(
        isButton: false,
        enabled: enabled,
        semanticLabel: [option.label, ?option.description].join('. '),
        onTap: () {
          AppHaptics.selection();
          _toggle(option.value);
        },
        builder: (context, focused, hovered) => ExcludeSemantics(
          child: Container(
            constraints: const BoxConstraints(minHeight: _rowHeight),
            padding: const EdgeInsets.symmetric(
              horizontal: AppSpacing.s12,
              vertical: AppSpacing.s8,
            ),
            decoration: BoxDecoration(
              color: hovered && enabled ? tokens.surfaceRaised : null,
              borderRadius: BorderRadius.circular(AppRadii.control),
            ),
            child: Row(
              spacing: AppSpacing.s12,
              children: [
                Icon(
                  chosen ? mark.on : mark.off,
                  size: AppSizes.icon20,
                  color: chosen ? tokens.accent : tokens.textSecondary,
                ),
                Expanded(
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        option.label,
                        style: AppText.ui.copyWith(color: quiet),
                      ),
                      if (option.description case final said?)
                        Text(
                          said,
                          style: AppText.caption.copyWith(
                            color: tokens.textSecondary,
                          ),
                        ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
