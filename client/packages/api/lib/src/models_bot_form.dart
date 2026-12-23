// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A small form a bot opens for the member who pressed its button. See
/// docs/decisions/0083-bot-token-reissue-select-menus-and-forms.md.
library;

import 'models_components.dart';

/// What a member does in a form's field.
enum BotFieldKind {
  text('text'),
  select('select'),
  radio('radio'),
  checkboxes('checkboxes'),
  checkbox('checkbox'),
  people('people'),
  roles('roles'),
  peopleAndRoles('people_and_roles'),
  channels('channels'),
  files('files');

  const BotFieldKind(this.wire);

  final String wire;

  /// One this build does not know is a text field: the server put into its
  /// placeholder that the app needs an update.
  static BotFieldKind fromWire(String? value) =>
      values.where((kind) => kind.wire == value).firstOrNull ?? text;

  bool get hasOptions => this == select || this == radio || this == checkboxes;

  /// Whether the answer is the ids of people, roles or channels.
  bool get isOfIds =>
      this == people ||
      this == roles ||
      this == peopleAndRoles ||
      this == channels;
}

/// What a ticked [BotFieldKind.checkbox] answers; an empty one answers nothing.
const String botBoxTicked = 'true';

class BotFormField {
  const BotFormField({
    required this.customId,
    required this.label,
    this.placeholder,
    this.value,
    this.required = true,
    this.multiline = false,
    this.maxLength = 200,
    this.minLength = 0,
    this.kind = BotFieldKind.text,
    this.description,
    this.prompt,
    this.options = const [],
    this.minValues = 1,
    this.maxValues = 1,
    this.checked = false,
    this.defaultValues = const [],
    this.channelKinds = const [],
    this.fileTypes = const [],
  });

  final String customId;
  final String label;

  /// Only of a text. Any other kind has [prompt], and here a hint for an app
  /// that does not know the kind.
  final String? placeholder;

  /// Prefilled text the member may change.
  final String? value;
  final bool required;
  final bool multiline;
  final int maxLength;

  /// Of an answer that is not empty.
  final int minLength;
  final BotFieldKind kind;

  /// Smaller text below the label.
  final String? description;

  /// What a menu shows while nothing is chosen.
  final String? prompt;
  final List<SelectChoice> options;
  final int minValues;
  final int maxValues;

  /// Whether a checkbox is ticked from the start.
  final bool checked;

  /// Ids chosen from the start.
  final List<String> defaultValues;

  /// Empty for every channel; else some of the kinds in `BotFormField` of the schema.
  final List<String> channelKinds;

  /// Endings (`.png`), types (`image/png`) or kinds (`image/*`); empty for any file.
  final List<String> fileTypes;

  /// What the bot chose before anybody touched the field.
  List<String> get chosenAtFirst => switch (kind) {
        BotFieldKind.checkbox => [if (checked) botBoxTicked],
        _ when kind.hasOptions => [
            for (final option in options)
              if (option.isDefault) option.value,
          ],
        _ => defaultValues,
      };

  /// Whether a file of this name and type is one the field takes, as the
  /// server judges it.
  bool takesFile(String filename, String contentType) {
    final name = filename.toLowerCase();
    return fileTypes.isEmpty ||
        fileTypes.map((one) => one.toLowerCase()).any((wanted) {
          if (!wanted.contains('/')) {
            final ending = wanted.replaceFirst(RegExp(r'^[*.]+'), '');
            return name.endsWith('.$ending');
          }
          return wanted.endsWith('/*')
              ? contentType.split('/').first == wanted.split('/').first
              : contentType == wanted;
        });
  }

  factory BotFormField.fromJson(Map<String, dynamic> json) => BotFormField(
        customId: json['custom_id'] as String,
        label: json['label'] as String,
        placeholder: json['placeholder'] as String?,
        value: json['value'] as String?,
        required: json['required'] as bool? ?? true,
        multiline: json['multiline'] as bool? ?? false,
        maxLength: json['max_length'] as int? ?? 200,
        minLength: json['min_length'] as int? ?? 0,
        kind: BotFieldKind.fromWire(json['kind'] as String?),
        description: json['description'] as String?,
        prompt: json['prompt'] as String?,
        options: [
          for (final one in json['options'] as List<dynamic>? ?? const [])
            SelectChoice.fromJson(one as Map<String, dynamic>),
        ],
        minValues: json['min_values'] as int? ?? 1,
        maxValues: json['max_values'] as int? ?? 1,
        checked: json['checked'] as bool? ?? false,
        defaultValues: _texts(json['default_values']),
        channelKinds: _texts(json['channel_kinds']),
        fileTypes: _texts(json['file_types']),
      );
}

List<String> _texts(Object? json) =>
    (json as List<dynamic>?)?.cast<String>() ?? const [];

/// Text between the fields, written like a message.
class BotFormText {
  const BotFormText({required this.at, required this.text});

  /// How many fields stand before it.
  final int at;
  final String text;

  factory BotFormText.fromJson(Map<String, dynamic> json) =>
      BotFormText(at: json['at'] as int, text: json['text'] as String);
}

class BotForm {
  const BotForm({
    required this.customId,
    required this.title,
    required this.fields,
    this.texts = const [],
    this.submitLabel,
  });

  final String customId;
  final String title;
  final String? submitLabel;
  final List<BotFormField> fields;

  /// In the order of [BotFormText.at].
  final List<BotFormText> texts;

  factory BotForm.fromJson(Map<String, dynamic> json) => BotForm(
        customId: json['custom_id'] as String,
        title: json['title'] as String,
        submitLabel: json['submit_label'] as String?,
        fields: (json['fields'] as List<dynamic>)
            .map((f) => BotFormField.fromJson(f as Map<String, dynamic>))
            .toList(growable: false),
        texts: [
          for (final one in json['texts'] as List<dynamic>? ?? const [])
            BotFormText.fromJson(one as Map<String, dynamic>),
        ],
      );
}
