// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// `<t:seconds:style>` as Discord has it: which codes are a time, the words
/// of each style, and one that counts on while it is on the screen.
library;

import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/messages/widgets/message_inline.dart';
import 'package:slimm_app/src/features/messages/widgets/message_text.dart';
import 'package:slimm_app/src/features/messages/widgets/message_time_text.dart';
import 'package:slimm_app/src/message_preview.dart';
import 'package:slimm_design_system/design_system.dart';

/// The moment of Discord's own examples, on whatever clock the test runs.
final int _seconds =
    DateTime(2021, 4, 20, 16, 20, 30).millisecondsSinceEpoch ~/ 1000;

String _said(String style, {bool use24Hour = true, DateTime? now}) =>
    describeTime(
      InlineTime(_seconds, style),
      use24Hour: use24Hour,
      now: now ?? DateTime(2025, 4, 21),
    );

Future<void> _pump(WidgetTester tester, String content) => tester.pumpWidget(
  ProviderScope(
    child: MaterialApp(
      theme: buildTheme(Brightness.light, AppTokens.light),
      home: Scaffold(
        body: MessageBody(content: content, knownUsernames: const {}),
      ),
    ),
  ),
);

void main() {
  test('every style has its words', () {
    expect(
      {for (final s in 'tTdDfFsSR'.split('')) s: _said(s)},
      {
        't': '16:20',
        'T': '16:20:30',
        'd': '2021-04-20',
        'D': 'April 20, 2021',
        'f': 'April 20, 2021 at 16:20',
        'F': 'Tuesday, April 20, 2021 at 16:20',
        's': '2021-04-20, 16:20',
        'S': '2021-04-20, 16:20:30',
        'R': '4 years ago',
      },
    );
    expect(_said('t', use24Hour: false), '4:20\u00A0PM');
    expect(_said('T', use24Hour: false), '4:20:30\u00A0PM');
  });

  test('a relative time is rounded to its largest unit, either way', () {
    final at = DateTime.fromMillisecondsSinceEpoch(_seconds * 1000);
    String ahead(Duration by) => _said('R', now: at.subtract(by));
    expect(ahead(Duration.zero), 'now');
    expect(ahead(const Duration(seconds: 1)), 'in 1 second');
    expect(ahead(const Duration(seconds: 59)), 'in 59 seconds');
    expect(ahead(const Duration(minutes: 1)), 'in 1 minute');
    expect(ahead(const Duration(minutes: 59, seconds: 40)), 'in 1 hour');
    expect(ahead(const Duration(hours: 1, minutes: 59)), 'in 2 hours');
    expect(ahead(const Duration(hours: 23, minutes: 20)), 'in 23 hours');
    expect(ahead(const Duration(hours: 23, minutes: 59)), 'in 1 day');
    expect(ahead(const Duration(days: 2)), 'in 2 days');
    expect(ahead(const Duration(days: 40)), 'in 1 month');
    expect(ahead(const Duration(days: 364)), 'in 1 year');
    expect(ahead(const Duration(minutes: -5)), '5 minutes ago');
    expect(ahead(const Duration(days: -365)), '1 year ago');
  });

  test('a time is only what the server takes for one', () {
    List<InlineTime> times(String text) =>
        parseInline(text).whereType<InlineTime>().toList();
    expect(times('at <t:100>').single.style, 'f');
    expect(times('at <t:-100:R>').single.seconds, -100);
    expect(times('<t:8640000000000>'), hasLength(1));
    for (final plain in [
      '<t:8640000000001>',
      '<t:5:x>',
      '<t:+5>',
      '<t:5:RR>',
      '<t:>',
      '<t:5',
      '<T:5>',
      '<t:123456789012345678>',
      '`<t:5>`',
    ]) {
      expect(times(plain), isEmpty, reason: plain);
    }
  });

  test('a time is read before the emoji name inside it', () {
    final nodes = parseInline('<t:100:R> :wave:');
    expect(nodes.first, isA<InlineTime>());
    expect(nodes.whereType<InlineEmoji>().single.raw, ':wave:');
  });

  test('plain text has the words, and code keeps the code', () {
    final written = rewriteTimes(
      'from <t:$_seconds:t> `<t:1:t>`\n```\n<t:2:t>\n```',
      use24Hour: true,
    );
    expect(written, 'from 16:20 `<t:1:t>`\n```\n<t:2:t>\n```');
    expect(plainPreview('on <t:$_seconds:D>'), 'on April 20, 2021');
  });

  testWidgets('a time stands in the text, the whole of it on hover', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    await _pump(tester, 'Starts <t:$_seconds:D>, be there');
    expect(find.text('April 20, 2021'), findsOneWidget);
    expect(find.byTooltip('Tuesday, April 20, 2021 at 4:20\u00A0PM'), findsOne);
    expect(
      find.bySemanticsLabel(RegExp('Tuesday, April 20, 2021 at 4:20\u00A0PM')),
      findsWidgets,
    );
    expect(find.textContaining('<t:'), findsNothing);
    semantics.dispose();
  });

  testWidgets('a relative time counts on by itself', (tester) async {
    var now = DateTime.fromMillisecondsSinceEpoch((_seconds - 62) * 1000);
    await withClock(Clock(() => now), () async {
      await _pump(tester, 'Ends <t:$_seconds:R>');
      expect(find.text('in 1 minute'), findsOneWidget);
      now = now.add(const Duration(seconds: 3));
      await tester.pump(const Duration(seconds: 3));
      expect(find.text('in 59 seconds'), findsOneWidget);
      now = now.add(const Duration(seconds: 1));
      await tester.pump(const Duration(milliseconds: 1001));
      expect(find.text('in 58 seconds'), findsOneWidget);
    });
    // Nothing may tick on once it is gone.
    await tester.pumpWidget(const SizedBox());
  });
}
