// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The words around a field of a bot's form.
library;

import 'package:slimm_api/api.dart' as api;

import 'bot_form_answers.dart' show fileTypesText;

String botFieldLabel(api.BotFormField field) =>
    field.required || field.kind == api.BotFieldKind.checkbox
    ? field.label
    : '${field.label} (optional)';

/// The bot's own description, and what the field takes where that is not plain.
String? botFieldHelper(api.BotFormField field) {
  final said = [?field.description, ?_hint(field)];
  if (said.isEmpty) return null;
  // The bot's words need not end like a sentence.
  final ends = RegExp(r'[.!?:]$').hasMatch(said.first);
  return said.length == 1 || ends ? said.join(' ') : said.join('. ');
}

String? _hint(api.BotFormField field) => switch (field.kind) {
  api.BotFieldKind.text =>
    field.minLength > 1 ? 'At least ${field.minLength} characters.' : null,
  api.BotFieldKind.checkbox => null,
  api.BotFieldKind.files => [
    ?_count(field, 'files'),
    if (field.fileTypes.isNotEmpty) 'Takes ${fileTypesText(field.fileTypes)}.',
  ].nonNulls.join(' ').orNull,
  _ => _count(field, null),
};

/// How many to choose, where that is not just one or any.
String? _count(api.BotFormField field, String? what) {
  final (min, max) = (field.minValues, field.maxValues);
  if (max <= 1) return null;
  final things = what == null ? '' : ' $what';
  if (min <= 1) {
    return max == field.options.length ? null : 'Up to $max$things.';
  }
  return min == max ? 'Choose $max$things.' : 'Choose $min to $max$things.';
}

extension on String {
  String? get orNull => isEmpty ? null : this;
}
