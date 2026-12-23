// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
import 'package:slimm_api/api.dart';
import 'package:test/test.dart';

void main() {
  test('a field is a text unless it says otherwise', () {
    final text = BotFormField.fromJson({'custom_id': 'a', 'label': 'A'});
    expect(text.kind, BotFieldKind.text);
    expect((text.required, text.minLength, text.maxLength), (true, 0, 200));
    final later = BotFormField.fromJson({
      'custom_id': 'a',
      'label': 'A',
      'kind': 'hologram',
      'placeholder': 'Update the app to answer this',
    });
    expect(later.kind, BotFieldKind.text);
    expect(later.placeholder, 'Update the app to answer this');
  });

  test('every kind of the schema is known by its name', () {
    expect([
      for (final kind in BotFieldKind.values) kind.wire
    ], [
      'text',
      'select',
      'radio',
      'checkboxes',
      'checkbox',
      'people',
      'roles',
      'people_and_roles',
      'channels',
      'files',
    ]);
  });

  test('a form is read with its texts and what is chosen from the start', () {
    final form = BotForm.fromJson({
      'custom_id': 'settings',
      'title': 'Settings',
      'texts': [
        {'at': 0, 'text': 'Hello'},
      ],
      'fields': [
        {
          'custom_id': 'day',
          'label': 'Day',
          'kind': 'select',
          'description': 'When',
          'prompt': 'Pick a day',
          'min_values': 0,
          'max_values': 3,
          'options': [
            {'label': 'Monday', 'value': 'mon', 'default': true},
            {'label': 'Tuesday', 'value': 'tue'},
          ],
        },
        {
          'custom_id': 'loud',
          'label': 'Loud',
          'kind': 'checkbox',
          'checked': true,
        },
        {
          'custom_id': 'where',
          'label': 'Where',
          'kind': 'channels',
          'channel_kinds': ['voice'],
          'default_values': ['c1'],
        },
      ],
    });
    expect((form.texts.single.at, form.texts.single.text), (0, 'Hello'));
    final [day, loud, where] = form.fields;
    expect((day.prompt, day.description), ('Pick a day', 'When'));
    expect((day.minValues, day.maxValues), (0, 3));
    expect(day.chosenAtFirst, ['mon']);
    expect(loud.chosenAtFirst, ['true']);
    expect(where.chosenAtFirst, ['c1']);
    expect(where.channelKinds, ['voice']);
  });

  test('which files a field takes is judged as the server does', () {
    BotFormField field(List<String> types) =>
        BotFormField(customId: 'f', label: 'F', fileTypes: types);
    expect(field([]).takesFile('a', 'text/plain'), isTrue);
    for (final one in ['.png', 'png', 'PNG', '*.png', 'image/*', 'image/png']) {
      expect(field([one]).takesFile('A.PNG', 'image/png'), isTrue, reason: one);
      expect(
        field([one]).takesFile('apng', 'text/plain'),
        isFalse,
        reason: one,
      );
    }
  });
}
