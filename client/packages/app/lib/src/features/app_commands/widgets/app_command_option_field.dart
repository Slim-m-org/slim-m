// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// One option of a command as a form field, by its type.
library;

import 'package:flutter/material.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart';

import '../../../widgets/labeled_field.dart';
import '../providers/app_command_draft.dart';
import 'app_command_pickers.dart';

/// A segmented control holds this many at most (docs/design/desktop-vs-mobile.md, rule 2).
const int _maxSegments = 4;

/// A longer answer would be cut in a segment.
const int _segmentChars = 12;

class AppCommandOptionField extends StatefulWidget {
  const AppCommandOptionField({
    super.key,
    required this.option,
    required this.draft,
    required this.channelId,
    required this.onChanged,
    this.enabled = true,
    this.autofocus = false,
    this.onSubmitted,
  });

  final api.AppCommandOption option;
  final AppCommandDraft draft;
  final String channelId;
  final ValueChanged<AppCommandEntry> onChanged;
  final bool enabled;
  final bool autofocus;
  final VoidCallback? onSubmitted;

  @override
  State<AppCommandOptionField> createState() => _AppCommandOptionFieldState();
}

class _AppCommandOptionFieldState extends State<AppCommandOptionField> {
  late final _text = TextEditingController(text: _entry.text);

  api.AppCommandOption get _option => widget.option;
  AppCommandEntry get _entry => widget.draft.entryOf(_option);

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  /// The few answers that fit side by side, or null when a list has to hold them.
  List<(String, Object)>? get _segments {
    final answers = _option.type == api.AppCommandOptionType.boolean
        ? const <(String, Object)>[('Yes', true), ('No', false)]
        : [for (final c in _option.choices) (c.name, c.value)];
    final room = _option.required ? _maxSegments : _maxSegments - 1;
    final fits =
        answers.length >= 2 &&
        answers.length <= room &&
        answers.every((a) => a.$1.length <= _segmentChars);
    return fits ? answers : null;
  }

  @override
  Widget build(BuildContext context) => LabeledField(
    label: _option.required ? _option.name : '${_option.name} (optional)',
    helper: switch (_option.type) {
      api.AppCommandOptionType.attachment =>
        'slim-m cannot send a file with a command yet.',
      api.AppCommandOptionType.unknown =>
        'This app does not know this kind of option.',
      _ => _option.description.isEmpty ? null : _option.description,
    },
    child: _control(),
  );

  Widget _control() {
    final slot = AppCommandSlot(
      option: _option,
      entry: _entry,
      onChanged: widget.onChanged,
      enabled: widget.enabled,
      problem: widget.draft.problemWith(_option),
      onSubmitted: widget.onSubmitted,
      autofocus: widget.autofocus,
    );
    if (_segments case final answers?) return _segmented(answers);
    if (_option.choices.isNotEmpty) return ChoicePicker(slot: slot);
    if (_option.autocomplete) {
      return SuggestionPicker(
        slot: slot,
        channelId: widget.channelId,
        draft: widget.draft,
      );
    }
    return switch (_option.type) {
      api.AppCommandOptionType.user ||
      api.AppCommandOptionType.role ||
      api.AppCommandOptionType.mentionable => PersonOrRolePicker(slot: slot),
      api.AppCommandOptionType.channel => ChannelPicker(slot: slot),
      api.AppCommandOptionType.integer ||
      api.AppCommandOptionType.number => _number(slot),
      api.AppCommandOptionType.text => _words(slot),
      _ => const SizedBox.shrink(),
    };
  }

  Widget _segmented(List<(String, Object)> answers) {
    // An optional answer can be taken back; a required one starts with none.
    final shown = <(String, Object?)>[
      if (!_option.required) ('Not set', null),
      ...answers,
    ];
    return IgnorePointer(
      ignoring: !widget.enabled,
      child: AppSegmentedControl.inline(
        semanticLabel: _option.name,
        wrapWhenTight: true,
        options: [for (final a in shown) AppSegmentedOption(label: a.$1)],
        selectedIndex: _option.required && _entry.picked == null
            ? -1
            : shown.indexWhere((a) => a.$2 == _entry.picked),
        onSegmentSelected: (index) =>
            widget.onChanged(AppCommandEntry(picked: shown[index].$2)),
      ),
    );
  }

  Widget _words(AppCommandSlot slot) => AppInput(
    controller: _text,
    autofocus: widget.autofocus,
    semanticLabel: _option.name,
    maxLength: _option.maxLength ?? kAppCommandTextMax,
    counterNearLimit: true,
    errorText: slot.problem,
    enabled: widget.enabled,
    onChanged: (text) => widget.onChanged(AppCommandEntry(text: text)),
    onSubmitted: (_) => widget.onSubmitted?.call(),
  );

  Widget _number(AppCommandSlot slot) => AppInput(
    controller: _text,
    autofocus: widget.autofocus,
    semanticLabel: _option.name,
    placeholder: _range,
    keyboardType: TextInputType.numberWithOptions(
      signed: (_option.minValue ?? -1) < 0,
      decimal: _option.type == api.AppCommandOptionType.number,
    ),
    errorText: slot.problem,
    enabled: widget.enabled,
    onChanged: (text) => widget.onChanged(AppCommandEntry(text: text)),
    onSubmitted: (_) => widget.onSubmitted?.call(),
  );

  String? get _range => switch ((_option.minValue, _option.maxValue)) {
    (final least?, final most?) => '$least to $most',
    (final least?, null) => 'At least $least',
    (null, final most?) => 'At most $most',
    _ => null,
  };
}
