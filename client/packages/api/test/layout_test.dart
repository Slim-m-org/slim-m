// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A bot's layout off the wire, and the form fields that are not typed in.
library;

import 'package:slimm_api/api.dart';
import 'package:test/test.dart';

void main() {
  test('every kind of piece is read, nested ones too', () {
    final layout = LayoutPiece.listFromJson([
      {'type': 'text', 'content': 'a'},
      {
        'type': 'container',
        'accent': 'green',
        'spoiler': true,
        'pieces': [
          {
            'type': 'section',
            'texts': ['b', 'c'],
            'thumbnail': {'image_token': 't', 'description': 'd'},
          },
          {
            'type': 'section',
            'texts': ['e'],
            'button': {'label': 'Go', 'style': 'success', 'custom_id': 'go'},
          },
          {'type': 'divider', 'line': false, 'large': true},
        ],
      },
      {
        'type': 'gallery',
        'items': [
          {'attachment_id': 'f', 'spoiler': true},
        ],
      },
      {'type': 'file', 'attachment_id': 'g', 'spoiler': false},
      {
        'type': 'row',
        'buttons': [
          {'label': 'Go', 'style': 'primary', 'custom_id': 'x'},
        ],
      },
    ]);
    expect((layout[0] as LayoutText).content, 'a');
    final frame = layout[1] as LayoutContainer;
    expect((frame.accent, frame.spoiler), (EmbedAccent.green, true));
    final [picture, button, divider] = frame.pieces;
    expect((picture as LayoutSection).texts, ['b', 'c']);
    expect(picture.thumbnail?.imageToken, 't');
    expect(picture.thumbnail?.description, 'd');
    expect((button as LayoutSection).button?.customId, 'go');
    expect((divider as LayoutDivider).line, isFalse);
    expect(divider.large, isTrue);
    expect((layout[2] as LayoutGallery).items.single.spoiler, isTrue);
    expect((layout[3] as LayoutFile).attachmentId, 'g');
    expect((layout[4] as LayoutRow).row.buttons.single.customId, 'x');
  });

  test('a layout with a piece this build does not know is not drawn half', () {
    const known = {'type': 'text', 'content': 'a'};
    const unknown = {'type': 'hologram'};
    expect(LayoutPiece.listFromJson(null), isEmpty);
    expect(LayoutPiece.listFromJson([known, unknown]), isEmpty);
    expect(
      LayoutPiece.listFromJson([
        known,
        {
          'type': 'container',
          'pieces': [known, unknown],
        },
      ]),
      isEmpty,
    );
  });

  test('a form field is a text field unless it says otherwise', () {
    final text = BotFormField.fromJson({'custom_id': 'a', 'label': 'A'});
    expect(text.kind, BotFieldKind.text);
    final menu = BotFormField.fromJson({
      'custom_id': 'b',
      'label': 'B',
      'kind': 'select',
      'description': 'pick',
      'options': [
        {'label': 'One', 'value': '1'},
      ],
      'min_values': 0,
      'max_values': 3,
      'chosen': ['1'],
    });
    expect(menu.kind, BotFieldKind.select);
    expect(menu.options.single.value, '1');
    expect((menu.minValues, menu.maxValues), (0, 3));
    expect(menu.chosen, ['1']);
  });
}
