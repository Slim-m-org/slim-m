// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The fields of a bot's form that are picked from and not typed in. The lists
/// open inside the form: a second surface over it would be a modal over a
/// modal (docs/design/desktop-vs-mobile.md, rule 4).
library;

import 'package:flutter/material.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart';

import '../../../widgets/labeled_field.dart';
import '../../app_commands/providers/app_command_draft.dart';
import '../../app_commands/widgets/app_command_pickers.dart';
import 'message_text.dart';

String botFieldLabel(api.BotFormField field) =>
    field.required ? field.label : '${field.label} (optional)';

class BotFormChoiceField extends StatelessWidget {
  const BotFormChoiceField({
    super.key,
    required this.field,
    required this.chosen,
    required this.ticked,
    required this.enabled,
    required this.onChosen,
    required this.onTicked,
  });

  final api.BotFormField field;

  /// Option values, or ids of people, roles and channels.
  final List<String> chosen;

  /// What a checkbox field holds.
  final bool ticked;
  final bool enabled;
  final ValueChanged<List<String>> onChosen;
  final ValueChanged<bool> onTicked;

  @override
  Widget build(BuildContext context) => switch (field.kind) {
    api.BotFieldKind.text => const SizedBox.shrink(),
    api.BotFieldKind.note => MessageBody(
      content: field.description ?? '',
      knownUsernames: const {},
      runnable: false,
    ),
    api.BotFieldKind.checkbox => _tick(context),
    api.BotFieldKind.radio ||
    api.BotFieldKind.checkboxes => _labelled(_InSight(this)),
    _ => _labelled(_Picked(this)),
  };

  Widget _labelled(Widget child) =>
      LabeledField(label: botFieldLabel(field), helper: _helper, child: child);

  String? get _helper {
    final (said, hint) = (field.description, _hint);
    if (said == null || hint == null) return said ?? hint;
    // The bot's words need not end like a sentence.
    final ends = RegExp(r'[.!?]$').hasMatch(said);
    return ends ? '$said $hint' : '$said. $hint';
  }

  /// How many to choose, where that is not just one.
  String? get _hint {
    final (min, max) = (field.minValues, field.maxValues);
    if (max <= 1) return null;
    if (min <= 1) return 'Up to $max.';
    return min == max ? 'Choose $max.' : 'Choose $min to $max.';
  }

  Widget _tick(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    return Row(
      spacing: AppSpacing.s12,
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // The switch says it; twice would be read twice.
              ExcludeSemantics(
                child: Text(
                  botFieldLabel(field),
                  style: AppText.ui.copyWith(color: tokens.textPrimary),
                ),
              ),
              if (field.description case final said?)
                Text(
                  said,
                  style: AppText.caption.copyWith(color: tokens.textSecondary),
                ),
            ],
          ),
        ),
        AppToggle(
          value: ticked,
          semanticLabel: botFieldLabel(field),
          onChanged: enabled ? onTicked : null,
        ),
      ],
    );
  }
}

/// Radio buttons and checkboxes: every option in sight, a tap chooses.
class _InSight extends StatelessWidget {
  const _InSight(this.host);

  final BotFormChoiceField host;

  void _toggle(String value) {
    final field = host.field;
    final chosen = host.chosen;
    if (field.kind == api.BotFieldKind.radio) {
      // An optional one can be taken back; there is no other way to say none.
      final again = chosen.contains(value) && !field.required;
      host.onChosen(again ? const [] : [value]);
    } else if (chosen.contains(value)) {
      host.onChosen([
        for (final one in chosen)
          if (one != value) one,
      ]);
    } else if (chosen.length < field.maxValues) {
      host.onChosen([...chosen, value]);
    }
  }

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    return DecoratedBox(
      decoration: BoxDecoration(
        border: Border.all(color: tokens.borderSubtle),
        borderRadius: BorderRadius.circular(AppRadii.control),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final option in host.field.options)
            _row(option, tokens, host.chosen.contains(option.value)),
        ],
      ),
    );
  }

  IconData _mark(bool chosen) {
    final mark = host.field.kind == api.BotFieldKind.radio
        ? AppIcons.radioMark
        : AppIcons.boxMark;
    return chosen ? mark.on : mark.off;
  }

  Widget _row(api.SelectChoice option, AppTokens tokens, bool chosen) =>
      AppListRow(
        label: option.label,
        subtitle: option.description,
        selected: chosen,
        stateDescription: chosen ? 'chosen' : 'not chosen',
        leading: Icon(
          _mark(chosen),
          size: AppSizes.icon16,
          color: chosen ? tokens.accent : tokens.textSecondary,
        ),
        onTap: host.enabled ? () => _toggle(option.value) : null,
      );
}

/// A menu, people, roles or channels: what is chosen, and a field to find
/// more while there is room for more.
class _Picked extends StatefulWidget {
  const _Picked(this.host);

  final BotFormChoiceField host;

  @override
  State<_Picked> createState() => _PickedState();
}

class _PickedState extends State<_Picked> {
  String _search = '';

  BotFormChoiceField get _host => widget.host;

  late final _option = api.AppCommandOption(
    name: _host.field.label,
    type: switch (_host.field.kind) {
      api.BotFieldKind.person => api.AppCommandOptionType.user,
      api.BotFieldKind.role => api.AppCommandOptionType.role,
      api.BotFieldKind.personOrRole => api.AppCommandOptionType.mentionable,
      api.BotFieldKind.channel => api.AppCommandOptionType.channel,
      _ => api.AppCommandOptionType.text,
    },
    choices: [
      for (final option in _host.field.options)
        api.AppCommandChoice(name: option.label, value: option.value),
    ],
    channelTypes: [
      for (final kind in _host.field.channelKinds)
        kind == 'voice' ? kDiscordVoice : kDiscordText,
    ],
  );

  late final _details = <Object, String>{
    for (final option in _host.field.options)
      if (option.description case final said?) option.value: said,
  };

  @override
  Widget build(BuildContext context) {
    final chosen = _host.chosen;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: AppSpacing.s4,
      children: [
        for (final value in chosen)
          _picker(
            key: ValueKey(value),
            entry: AppCommandEntry(picked: value),
            // Its only change is to be cleared.
            onChanged: (_) => _host.onChosen([
              for (final one in chosen)
                if (one != value) one,
            ]),
          ),
        if (chosen.length < _host.field.maxValues)
          _picker(
            key: const ValueKey('find'),
            entry: AppCommandEntry(text: _search),
            onChanged: (entry) {
              final picked = entry.picked;
              setState(() => _search = picked == null ? entry.text : '');
              if (picked != null) _host.onChosen([...chosen, '$picked']);
            },
          ),
      ],
    );
  }

  Widget _picker({
    required Key key,
    required AppCommandEntry entry,
    required ValueChanged<AppCommandEntry> onChanged,
  }) {
    final slot = AppCommandSlot(
      option: _option,
      entry: entry,
      onChanged: onChanged,
      enabled: _host.enabled,
      taken: entry.picked == null ? {..._host.chosen} : const {},
      details: _details,
    );
    return KeyedSubtree(
      key: key,
      child: switch (_host.field.kind) {
        api.BotFieldKind.person ||
        api.BotFieldKind.role ||
        api.BotFieldKind.personOrRole => PersonOrRolePicker(slot: slot),
        api.BotFieldKind.channel => ChannelPicker(slot: slot),
        _ => ChoicePicker(slot: slot),
      },
    );
  }
}
