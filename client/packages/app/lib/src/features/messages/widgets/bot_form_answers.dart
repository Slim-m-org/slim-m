// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What a person has entered into a bot's form so far, and whether it can be
/// sent. The rules are the server's own (crates/slimm-server/src/components/form/answers.rs).
library;

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart' show TextEditingController;
import 'package:slimm_api/api.dart' as api;

import '../../composer/widgets/composer_attachments.dart';

class BotFormAnswers extends ChangeNotifier {
  /// [staging] makes the holder of the files of one field.
  BotFormAnswers(
    this.form, {
    required AttachmentStagingController Function(api.BotFormField) staging,
  }) {
    for (final field in form.fields) {
      final id = field.customId;
      switch (field.kind) {
        case api.BotFieldKind.text:
          _typed[id] = TextEditingController(text: field.value)
            ..addListener(notifyListeners);
        case api.BotFieldKind.files:
          _files[id] = staging(field)..addListener(notifyListeners);
        case _:
          _chosen[id] = field.chosenAtFirst;
      }
    }
  }

  final api.BotForm form;
  final _typed = <String, TextEditingController>{};
  final _chosen = <String, List<String>>{};
  final _files = <String, AttachmentStagingController>{};

  TextEditingController typed(api.BotFormField field) =>
      _typed[field.customId]!;

  AttachmentStagingController files(api.BotFormField field) =>
      _files[field.customId]!;

  /// Whether the form asks for files, and whether any are given.
  bool get hasFiles => _files.isNotEmpty;
  bool get givesFiles => _files.values.any((files) => !files.isEmpty);

  List<String> chosen(api.BotFormField field) =>
      _chosen[field.customId] ?? const [];

  void choose(api.BotFormField field, List<String> values) {
    _chosen[field.customId] = values;
    notifyListeners();
  }

  /// Whether closing now would lose something.
  bool get isChanged => form.fields.any(
    (field) => switch (field.kind) {
      api.BotFieldKind.text => typed(field).text != (field.value ?? ''),
      api.BotFieldKind.files => !files(field).isEmpty,
      _ => !listEquals(chosen(field), field.chosenAtFirst),
    },
  );

  bool get isComplete => form.fields.every(_isAnswered);

  bool _isAnswered(api.BotFormField field) {
    if (field.kind == api.BotFieldKind.text) {
      final text = typed(field).text;
      if (text.trim().isEmpty) return !field.required;
      final sent = field.multiline ? text.trimRight() : text.trim();
      return sent.runes.length >= field.minLength;
    }
    if (field.kind != api.BotFieldKind.files) {
      return _counts(field, chosen(field).length);
    }
    final given = files(field);
    return !given.hasBlockingAttachment &&
        given.items.every((file) => refusedFile(field, file) == null) &&
        _counts(field, given.items.length);
  }

  /// None is right wherever a choice is not required, whatever the least is.
  bool _counts(api.BotFormField field, int count) => count == 0
      ? !field.required
      : count >= field.minValues && count <= field.maxValues;

  Map<String, String> get fields => {
    for (final MapEntry(:key, :value) in _typed.entries) key: value.text,
  };

  /// Every field that is not typed in, also an empty one: what is left out
  /// keeps what the bot chose.
  Map<String, List<String>> get choices => {
    ..._chosen,
    for (final MapEntry(:key, :value) in _files.entries) key: value.readyIds,
  };

  @override
  void dispose() {
    for (final one in [..._typed.values, ..._files.values]) {
      one.dispose();
    }
    super.dispose();
  }
}

/// Why [file] cannot be given in [field], or null. Only an uploaded one says
/// what it really is.
String? refusedFile(api.BotFormField field, StagedAttachment file) {
  if (file is! UploadedAttachment) return null;
  final attachment = file.attachment;
  return field.takesFile(file.filename, attachment.contentType)
      ? null
      : '${file.filename} cannot be used here. '
            'This field takes ${fileTypesText(field.fileTypes)}.';
}

/// `.png, .jpg and videos` for `.png`, `jpg` and `video/*`.
String fileTypesText(List<String> types) {
  final said = [
    for (final type in types)
      switch (type.toLowerCase()) {
        'image/*' => 'pictures',
        'video/*' => 'videos',
        'audio/*' => 'audio files',
        'text/*' => 'text files',
        final wanted when wanted.contains('/') => wanted,
        final wanted => '.${wanted.replaceFirst(RegExp(r'^[*.]+'), '')}',
      },
  ];
  return said.length < 2
      ? said.join()
      : '${said.take(said.length - 1).join(', ')} and ${said.last}';
}
