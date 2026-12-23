// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// When a bot's form may be sent, and what is sent then.
library;

import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/composer/widgets/composer_attachments.dart';
import 'package:slimm_app/src/features/messages/widgets/bot_form_answers.dart';
import 'package:slimm_app/src/features/messages/widgets/bot_form_labels.dart';

BotFormAnswers _answers(
  api.BotFormField field, {
  String contentType = 'image/png',
}) {
  final answers = BotFormAnswers(
    api.BotForm(customId: 'f', title: 'F', fields: [field]),
    staging: (field) => AttachmentStagingController(
      limit: field.maxValues,
      upload: (body, filename, _) async => api.Attachment(
        id: 'up-$filename',
        filename: filename,
        contentType: contentType,
        size: 4,
      ),
    ),
  );
  addTearDown(answers.dispose);
  return answers;
}

void main() {
  test('a text is held to its least length once it says anything', () {
    const field = api.BotFormField(
      customId: 'why',
      label: 'Why',
      required: false,
      minLength: 3,
    );
    final answers = _answers(field);
    expect(answers.isComplete, isTrue, reason: 'nobody has to answer');
    for (final (typed, complete) in [
      ('ab', false),
      (' ab ', false),
      ('abc', true),
      ('   ', true),
    ]) {
      answers.typed(field).text = typed;
      expect(answers.isComplete, complete, reason: '"$typed"');
    }
    expect(answers.isChanged, isTrue);
    expect(answers.fields, {'why': '   '});
    expect(answers.choices, isEmpty);
  });

  test('none or enough: a choice that is not required may stay empty', () {
    const field = api.BotFormField(
      customId: 'who',
      label: 'Who',
      kind: api.BotFieldKind.people,
      required: false,
      minValues: 2,
      maxValues: 3,
      defaultValues: ['u1'],
    );
    final answers = _answers(field);
    expect(answers.isChanged, isFalse);
    expect(answers.isComplete, isFalse, reason: 'one is too few');
    answers.choose(field, const []);
    expect(answers.isComplete, isTrue);
    expect(answers.isChanged, isTrue);
    expect(answers.choices, {'who': <String>[]});
    answers.choose(field, const ['u1', 'u2']);
    expect(answers.isComplete, isTrue);
  });

  test('a file of a kind the field does not take holds the form', () async {
    const field = api.BotFormField(
      customId: 'proof',
      label: 'Proof',
      kind: api.BotFieldKind.files,
      fileTypes: ['.png', 'video/*'],
    );
    final answers = _answers(field, contentType: 'text/plain');
    final files = answers.files(field);
    expect(answers.isComplete, isFalse, reason: 'one is asked for');
    final adding = files.stage(Uint8List(4), 'notes.txt');
    expect(answers.isComplete, isFalse, reason: 'still on its way');
    await adding;
    await Future<void>.delayed(Duration.zero);
    expect(
      refusedFile(field, files.items.single),
      'notes.txt cannot be used here. This field takes .png and videos.',
    );
    expect(answers.isComplete, isFalse);

    files.remove(files.items.single.localId);
    await files.stage(Uint8List(5), 'proof.png');
    await Future<void>.delayed(Duration.zero);
    expect(answers.isComplete, isTrue);
    expect(answers.givesFiles, isTrue);
    expect(answers.choices, {
      'proof': ['up-proof.png'],
    });
    await files.stage(Uint8List(6), 'more.png');
    expect(
      files.refusal,
      'more.png was not added: one message holds up to 1 file.',
    );
  });

  test('a field says what it takes', () {
    String? helper(
      api.BotFieldKind kind, {
      String? description,
      int min = 1,
      int max = 1,
      List<String> types = const [],
    }) => botFieldHelper(
      api.BotFormField(
        customId: 'f',
        label: 'F',
        kind: kind,
        description: description,
        minValues: min,
        maxValues: max,
        fileTypes: types,
      ),
    );
    const files = api.BotFieldKind.files;
    expect(helper(files), isNull);
    expect(helper(files, max: 3), 'Up to 3 files.');
    expect(helper(files, min: 2, max: 2), 'Choose 2 files.');
    expect(
      helper(files, max: 2, description: 'Of the bug', types: ['image/*']),
      'Of the bug. Up to 2 files. Takes pictures.',
    );
    expect(helper(api.BotFieldKind.people, min: 2, max: 4), 'Choose 2 to 4.');
    expect(
      botFieldLabel(
        const api.BotFormField(
          customId: 'b',
          label: 'Loud',
          kind: api.BotFieldKind.checkbox,
          required: false,
        ),
      ),
      'Loud',
      reason: 'a box is never asked for, so it does not say so',
    );
  });
}
