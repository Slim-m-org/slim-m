// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The `#` trigger and the two forms of a channel link, as string cases.
library;

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/channels/providers/linkable_channels.dart';
import 'package:slimm_app/src/features/composer/widgets/channel_links.dart';
import 'package:slimm_app/src/features/composer/widgets/composer_autocomplete_items.dart';
import 'package:slimm_app/src/features/composer/widgets/composer_autocomplete_query.dart';
import 'package:slimm_app/src/features/composer/widgets/composer_text_controller.dart';
import 'package:slimm_app/src/message_preview.dart';

const _general = '00000000-0000-7000-8000-000000000001';
const _voice = '00000000-0000-7000-8000-000000000002';
const _night = '00000000-0000-7000-8000-000000000003';
const _issue = '00000000-0000-7000-8000-000000000004';
const _hidden = '00000000-0000-7000-8000-000000000009';

LinkableChannel _channel(String id, String name, [String kind = 'text']) =>
    (id: id, name: name, kind: kind, restricted: false, categoryId: null);

final _channels = [
  _channel(_general, 'general'),
  _channel(_voice, 'General', 'voice'),
  _channel(_night, 'Game Night', 'voice'),
  _channel(_issue, '2024'),
];

AutocompleteQuery? _query(String text) =>
    autocompleteQueryAt(text, text.length);

List<String> _offered(String text) => [
  for (final s in autocompleteSuggestions(
    query: _query(text)!,
    custom: const [],
    members: const [],
    channels: _channels,
  ))
    s.label,
];

void main() {
  group('the # trigger', () {
    test('opens at a word start, empty or with a term', () {
      expect(_query('#')!.kind, AutocompleteKind.channel);
      expect(_query('see #Gen')!.term, 'gen');
    });

    test('stays closed where # is not a channel', () {
      for (final text in [
        '# ',
        '# heading',
        '## ',
        'a#gen',
        'C#',
        'https://x.example/page#gen',
        '`#gen',
        '```\n#include',
      ]) {
        expect(_query(text), isNull, reason: text);
      }
    });

    test('matches names as @ does, in the rail order on a tie', () {
      expect(_offered('#gen'), ['general', 'General']);
      expect(_offered('#nig'), ['Game Night']);
      expect(_offered('#'), ['general', 'General', 'Game Night', '2024']);
    });

    test('a number or a colour only matches the start of a name', () {
      expect(_offered('#202'), ['2024']);
      expect(_offered('#024'), isEmpty);
      expect(_offered('#ff8800'), isEmpty);
      expect(_offered('#123'), isEmpty);
    });
  });

  group('the wire form', () {
    String wire(String text) => channelWireText(text, _channels);

    test('a name typed in full links, as a typed @name mentions', () {
      expect(wire('see #general.'), 'see <#$_general>.');
      expect(wire('#GAME night, then'), '<#$_night>, then');
      expect(wire('**#general**'), '**<#$_general>**');
    });

    test('everything else is left as typed', () {
      for (final text in [
        '# general',
        '## general',
        'a#general',
        '#generals',
        '#general-chat',
        '#general.v2',
        '#123 and #ff8800',
        '#2024',
        r'\#general',
        'https://x.example/#general',
        '[part](#general)',
        'a `#general` span',
        '```\n#general\n```',
        'no such #channel',
      ]) {
        expect(wire(text), text, reason: text);
      }
    });

    test('a picked number links', () {
      expect(
        channelWireText(
          '#2024',
          _channels,
          links: const [ChannelLink(start: 0, name: '2024', id: _issue)],
        ),
        '<#$_issue>',
      );
    });

    test('a pick keeps two same-named channels apart', () {
      expect(
        channelWireText(
          '#general and #General',
          _channels,
          links: const [ChannelLink(start: 13, name: 'General', id: _voice)],
        ),
        '<#$_general> and <#$_voice>',
      );
      expect(
        channelWireText('#general', _channels, picked: {'general': _voice}),
        '<#$_voice>',
      );
    });

    test('content shows names and saves the same links', () {
      const content =
          'in <#$_voice> or <#$_general>, not <#$_hidden>, `<#$_night>`';
      final field = channelFieldText(content, _channels);
      expect(
        field.text,
        'in #General or #general, not <#$_hidden>, `<#$_night>`',
      );
      expect(
        channelWireText(field.text, _channels, links: field.links),
        content,
      );
    });

    test('a link run into a word stays an id rather than being lost', () {
      const content = 'a<#$_general> <#$_general>s';
      expect(channelFieldText(content, _channels).text, content);
    });
  });

  test('nothing inside a web address becomes a link', () {
    for (final text in [
      'https://x.y/a_#general',
      'https://x.y/(#general',
      'https://x.y/a*#general',
      'https://x.y/~#general',
      'www.x.y/|#general',
    ]) {
      expect(channelWireText(text, _channels), text, reason: text);
    }
  });

  test('editing does not link a name the message held as plain words', () {
    const content = 'our #general rule, see <#$_night>';
    final field = channelFieldText(content, _channels);
    expect(channelWireText(field.text, _channels, links: field.links), content);
  });

  test('a remembered pick does not link a number', () {
    expect(
      channelWireText('rule #2024', _channels, picked: {'2024': _issue}),
      'rule #2024',
    );
  });

  group('a link in the field', () {
    ComposerTextController field() =>
        ComposerTextController()
          ..setFieldText(channelFieldText('to <#$_voice> now', _channels));

    String wire(ComposerTextController c) =>
        channelWireText(c.text, _channels, links: c.channelLinks);

    void edit(ComposerTextController c, String text, int caret) =>
        c.value = TextEditingValue(
          text: text,
          selection: TextSelection.collapsed(offset: caret),
        );

    test('moves with the text before it', () {
      final c = field();
      edit(c, 'go to #General now', 3);
      expect(wire(c), 'go to <#$_voice> now');
      edit(c, '#General now', 0);
      expect(wire(c), '<#$_voice> now');
    });

    test('survives a second #general typed in front of it', () {
      final c = field();
      edit(c, 'to #general #General now', 12);
      expect(wire(c), 'to <#$_general> <#$_voice> now');
    });

    test('is dropped once its own text is edited', () {
      final c = field();
      edit(c, 'to #Genera now', 10);
      expect(c.channelLinks, isEmpty);
    });
  });

  test('a preview names a channel the reader has, and no other', () {
    expect(
      plainPreview(
        'see <#$_general> and **<#$_hidden>**',
        channelNames: {_general: 'general'},
      ),
      'see #general and #channel',
    );
  });
}
