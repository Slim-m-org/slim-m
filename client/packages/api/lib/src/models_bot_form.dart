// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A small form a bot opens for the member who pressed its button. See
/// docs/decisions/0083-bot-token-reissue-select-menus-and-forms.md.
library;

import 'models_components.dart';

/// What a member does in a form's field.
enum BotFieldKind {
  text('text'),

  /// Nothing: its description is a text to read.
  note('note'),
  select('select'),
  radio('radio'),
  checkboxes('checkboxes'),
  checkbox('checkbox'),
  person('person'),
  role('role'),
  personOrRole('person_or_role'),
  channel('channel');

  const BotFieldKind(this.wire);

  final String wire;

  /// The server only sends a kind this build said it can draw, so an unknown
  /// one is a text field from before kinds existed.
  static BotFieldKind fromWire(String? value) =>
      values.where((kind) => kind.wire == value).firstOrNull ?? text;

  bool get hasOptions => this == select || this == radio || this == checkboxes;

  /// Whether the answer is the ids of people, roles or channels.
  bool get isPicked =>
      this == person || this == role || this == personOrRole || this == channel;
}

class BotFormField {
  const BotFormField({
    required this.customId,
    required this.label,
    this.placeholder,
    this.value,
    this.required = true,
    this.multiline = false,
    this.maxLength = 200,
    this.kind = BotFieldKind.text,
    this.description,
    this.options = const [],
    this.minValues = 1,
    this.maxValues = 1,
    this.chosen = const [],
    this.channelKinds = const [],
  });

  final String customId;
  final String label;
  final String? placeholder;

  /// Prefilled text the member may change.
  final String? value;
  final bool required;
  final bool multiline;
  final int maxLength;
  final BotFieldKind kind;

  /// Smaller text below the label; the whole text of a note.
  final String? description;
  final List<SelectChoice> options;
  final int minValues;
  final int maxValues;

  /// Chosen when the form opens: option values, or ids.
  final List<String> chosen;

  /// `text` or `voice`; empty for every channel.
  final List<String> channelKinds;

  factory BotFormField.fromJson(Map<String, dynamic> json) => BotFormField(
        customId: json['custom_id'] as String,
        label: json['label'] as String,
        placeholder: json['placeholder'] as String?,
        value: json['value'] as String?,
        required: json['required'] as bool? ?? true,
        multiline: json['multiline'] as bool? ?? false,
        maxLength: json['max_length'] as int? ?? 200,
        kind: BotFieldKind.fromWire(json['kind'] as String?),
        description: json['description'] as String?,
        options: [
          for (final one in json['options'] as List<dynamic>? ?? const [])
            SelectChoice.fromJson(one as Map<String, dynamic>),
        ],
        minValues: json['min_values'] as int? ?? 1,
        maxValues: json['max_values'] as int? ?? 1,
        chosen: _texts(json['chosen']),
        channelKinds: _texts(json['channel_kinds']),
      );
}

List<String> _texts(Object? json) =>
    (json as List<dynamic>?)?.cast<String>() ?? const [];

class BotForm {
  const BotForm({
    required this.customId,
    required this.title,
    required this.fields,
    this.submitLabel,
  });

  final String customId;
  final String title;
  final String? submitLabel;
  final List<BotFormField> fields;

  factory BotForm.fromJson(Map<String, dynamic> json) => BotForm(
        customId: json['custom_id'] as String,
        title: json['title'] as String,
        submitLabel: json['submit_label'] as String?,
        fields: (json['fields'] as List<dynamic>)
            .map((f) => BotFormField.fromJson(f as Map<String, dynamic>))
            .toList(growable: false),
      );
}
