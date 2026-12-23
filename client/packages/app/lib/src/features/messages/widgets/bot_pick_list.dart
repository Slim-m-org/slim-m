// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Options, people, roles or channels: what is chosen, and a field to find
/// more while there is room for more. Shared by a bot's form and its menus.
library;

import 'package:flutter/material.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart';

import '../../app_commands/providers/app_command_draft.dart';
import '../../app_commands/widgets/app_command_pickers.dart';

class BotPickList extends StatefulWidget {
  const BotPickList({
    super.key,
    required this.label,
    required this.kind,
    required this.maxValues,
    required this.chosen,
    required this.onChosen,
    this.options = const [],
    this.channelKinds = const [],
    this.prompt,
    this.enabled = true,
    this.autofocus = false,
    this.onSearch,
  });

  final String label;
  final api.BotFieldKind kind;
  final int maxValues;

  /// Option values, or ids of people, roles and channels.
  final List<String> chosen;
  final ValueChanged<List<String>> onChosen;
  final List<api.SelectChoice> options;
  final List<String> channelKinds;

  /// What the empty field shows, in the bot's words.
  final String? prompt;
  final bool enabled;
  final bool autofocus;

  /// Told what is typed and not picked, for whoever would lose it. With it, a
  /// name typed in full counts as picked once the field is left.
  final ValueChanged<String>? onSearch;

  @override
  State<BotPickList> createState() => _BotPickListState();
}

class _BotPickListState extends State<BotPickList> {
  String _search = '';

  late final _option = api.AppCommandOption(
    name: widget.label,
    type: switch (widget.kind) {
      api.BotFieldKind.people => api.AppCommandOptionType.user,
      api.BotFieldKind.roles => api.AppCommandOptionType.role,
      api.BotFieldKind.peopleAndRoles => api.AppCommandOptionType.mentionable,
      api.BotFieldKind.channels => api.AppCommandOptionType.channel,
      _ => api.AppCommandOptionType.text,
    },
    choices: [
      for (final option in widget.options)
        api.AppCommandChoice(name: option.label, value: option.value),
    ],
  );

  late final _details = <Object, String>{
    for (final option in widget.options)
      if (option.description case final said?) option.value: said,
  };

  @override
  Widget build(BuildContext context) {
    final chosen = widget.chosen;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: AppSpacing.s4,
      children: [
        for (final value in chosen)
          _picker(
            key: ValueKey(value),
            entry: AppCommandEntry(picked: value),
            // Its only change is to be cleared.
            onChanged: (_) => widget.onChosen([
              for (final one in chosen)
                if (one != value) one,
            ]),
          ),
        if (chosen.length < widget.maxValues)
          _picker(
            key: const ValueKey('find'),
            entry: AppCommandEntry(text: _search),
            autofocus: widget.autofocus,
            onChanged: (entry) {
              final picked = entry.picked;
              setState(() => _search = picked == null ? entry.text : '');
              widget.onSearch?.call(_search);
              if (picked != null) widget.onChosen([...chosen, '$picked']);
            },
          ),
      ],
    );
  }

  Widget _picker({
    required Key key,
    required AppCommandEntry entry,
    required ValueChanged<AppCommandEntry> onChanged,
    bool autofocus = false,
  }) {
    final slot = AppCommandSlot(
      option: _option,
      entry: entry,
      onChanged: onChanged,
      enabled: widget.enabled,
      autofocus: autofocus,
      staysOpen: widget.chosen.length + 1 < widget.maxValues,
      takesExact: widget.onSearch != null,
      taken: entry.picked == null ? {...widget.chosen} : const {},
      details: _details,
      prompt: widget.prompt,
    );
    return KeyedSubtree(
      key: key,
      child: switch (widget.kind) {
        api.BotFieldKind.people ||
        api.BotFieldKind.roles ||
        api.BotFieldKind.peopleAndRoles => PersonOrRolePicker(slot: slot),
        api.BotFieldKind.channels => ChannelPicker(
          slot: slot,
          kinds: widget.channelKinds,
        ),
        _ => ChoicePicker(slot: slot),
      },
    );
  }
}
