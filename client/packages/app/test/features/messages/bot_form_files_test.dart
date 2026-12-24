// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A form that asks for files: it says who gets them, uploads what is picked
/// or dropped, and sends their ids to the bot.
library;

import 'dart:async';
import 'dart:convert';

import 'package:desktop_drop/desktop_drop.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/members/providers/user_profiles.dart';
import 'package:slimm_app/src/features/messages/widgets/attachment_picker.dart';
import 'package:slimm_app/src/features/messages/widgets/bot_form_sheet.dart';
import 'package:slimm_app/src/widgets/app_drop_zone.dart';

import '../composer/composer_harness.dart' show FakePlatformFile;
import 'bot_form_harness.dart';

api.BotForm _form({int most = 2, List<String> types = const []}) => api.BotForm(
  customId: 'report',
  title: 'Remind me',
  submitLabel: 'Set reminder',
  fields: [
    api.BotFormField(
      customId: 'proof',
      label: 'Proof',
      kind: api.BotFieldKind.files,
      maxValues: most,
      fileTypes: types,
    ),
  ],
);

http.Response _json(Object body, [int status = 200]) => http.Response(
  jsonEncode(body),
  status,
  headers: {'content-type': 'application/json'},
);

/// Stores whatever is uploaded as a picture called what it was called.
http.Response _store(http.Request request) {
  if (!request.url.path.endsWith('/attachments')) return _json({}, 404);
  final name = request.url.queryParameters['filename']!;
  return _json({
    'id': 'up-$name',
    'filename': name,
    'content_type': name.endsWith('.png') ? 'image/png' : 'text/plain',
    'size': 4,
  });
}

Future<BotFormHarness> _open(
  WidgetTester tester,
  api.BotForm form, {
  FutureOr<http.Response> Function(http.Request) server = _store,
  List<String> picks = const ['one.png'],
  int status = 200,
  double width = 1280,
}) async {
  final h = await pumpBotForm(
    tester,
    status: status,
    width: width,
    other: server,
    overrides: [
      userProfileProvider.overrideWith(
        (ref, id) async => const api.UserProfile(
          id: 'b1',
          username: 'honeypot',
          displayName: 'Honeypot',
          createdAt: 1,
        ),
      ),
      attachmentBatchPickerProvider.overrideWith(
        (ref, source) =>
            () async => [
              for (final (at, name) in picks.indexed)
                FakePlatformFile(
                  name,
                  Uint8List.fromList([at, 2, 3, name.length]),
                ),
            ],
      ),
    ],
  );
  h.events.add(
    api.InteractionForm(
      interactionId: 'i1',
      channelId: 'c1',
      messageId: 'm1',
      botId: 'b1',
      form: form,
    ),
  );
  await _settle(tester);
  return h;
}

/// Uploads and limits are asked for over several turns of the event loop.
Future<void> _settle(WidgetTester tester) async {
  for (var turn = 0; turn < 8; turn++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

Future<void> _tap(WidgetTester tester, String label) async {
  await tester.ensureVisible(find.text(label));
  await tester.tap(find.text(label));
  await _settle(tester);
}

/// Elsewhere photos and files are two buttons.
final _desktop = TargetPlatformVariant.only(TargetPlatform.linux);

void main() {
  testWidgets('says who gets the files, uploads them and sends their ids', (
    tester,
  ) async {
    final h = await _open(tester, _form(), picks: ['one.png', 'two.png']);
    expect(
      find.text(
        'Files you add go to Honeypot when you send the form. '
        'It can download and keep them.',
      ),
      findsOneWidget,
    );
    await _tap(tester, 'Set reminder');
    expect(find.text('Add a file.'), findsOneWidget);
    expect(find.bySemanticsLabel('Add files: Proof'), findsOneWidget);
    await _tap(tester, 'Add files');
    expect(find.text('one.png'), findsOneWidget);
    expect(find.text('4 B'), findsNWidgets(2));
    expect(find.text('Add files'), findsNothing, reason: 'two is the most');
    expect(find.text('Add a file.'), findsNothing);

    await _tap(tester, 'Set reminder');
    expect(h.requests.single['choices'], {
      'proof': ['up-one.png', 'up-two.png'],
    });
    expect(
      tester.getSemantics(find.bySemanticsLabel('Remove attachment one.png')),
      isSemantics(isButton: true, hasEnabledState: true, isEnabled: false),
      reason: 'nothing changes while it is being sent',
    );
    await tester.pump(botFormTimeout + const Duration(seconds: 1));
  }, variant: _desktop);

  testWidgets('holds the submit while a file is on its way', (tester) async {
    final gate = Completer<void>();
    final h = await _open(
      tester,
      _form(),
      server: (request) async {
        if (request.url.path.endsWith('/attachments')) await gate.future;
        return _store(request);
      },
    );
    await _tap(tester, 'Add files');
    expect(find.text('one.png'), findsOneWidget);
    await _tap(tester, 'Set reminder');
    expect(find.text('A file is still being uploaded.'), findsOneWidget);
    expect(h.requests, isEmpty);
    gate.complete();
    await _settle(tester);
    expect(find.text('A file is still being uploaded.'), findsNothing);
  }, variant: _desktop);

  testWidgets('a field for one file swaps it', (tester) async {
    final names = ['one.png'];
    final h = await _open(tester, _form(most: 1), picks: names);
    await _tap(tester, 'Choose file');
    names[0] = 'other.png';
    await _tap(tester, 'Choose other file');
    expect(find.text('one.png'), findsNothing);
    await _tap(tester, 'Set reminder');
    expect(h.requests.single['choices'], {
      'proof': ['up-other.png'],
    });
    await tester.pump(botFormTimeout + const Duration(seconds: 1));
  }, variant: _desktop);

  testWidgets('a refused file does not take the place of the good one', (
    tester,
  ) async {
    final names = ['one.png'];
    var storage = 200;
    final h = await _open(
      tester,
      _form(most: 1, types: ['.png']),
      picks: names,
      server: (request) => switch (request.url.path) {
        final path when path.endsWith('/version') => _json({
          'name': 'slimm',
          'protocol': 1,
          'version': '1.0.0',
          'max_attachment_bytes': 5,
        }),
        _ when storage != 200 => _json({'error': 'full'}, storage),
        _ => _store(request),
      },
    );
    await _tap(tester, 'Choose file');
    Future<void> dropped(String name, int size) async {
      final zone = tester.widget<AppDropZone>(find.bySubtype<AppDropZone>());
      zone.onDrop([
        DropItemFile.fromData(
          Uint8List.fromList(List.filled(size, name.length)),
          name: name,
          path: name,
          length: size,
        ),
      ], Offset.zero);
      await _settle(tester);
    }

    await dropped('huge.png', 50);
    expect(find.textContaining('huge.png is 50 B, over'), findsOneWidget);
    expect(find.text('one.png'), findsOneWidget, reason: 'too large');

    await dropped('notes.txt', 3);
    expect(find.textContaining('notes.txt cannot be used'), findsOneWidget);
    expect(find.text('one.png'), findsOneWidget, reason: 'the wrong kind');

    storage = 507;
    await dropped('late.png', 3);
    expect(find.text('notes.txt'), findsNothing, reason: 'made way');
    expect(find.text('late.png'), findsOneWidget);
    expect(find.text('one.png'), findsOneWidget, reason: 'not stored');
    await tester.tap(find.bySemanticsLabel('Remove attachment late.png'));
    await _settle(tester);
    await _tap(tester, 'Set reminder');
    expect(h.requests.single['choices'], {
      'proof': ['up-one.png'],
    });
    await tester.pump(botFormTimeout + const Duration(seconds: 1));
  }, variant: _desktop);

  testWidgets('a wrong kind of file is named and holds the submit', (
    tester,
  ) async {
    final h = await _open(tester, _form(types: ['.png']), picks: ['notes.txt']);
    expect(find.text('Up to 2 files. Takes .png.'), findsOneWidget);
    await _tap(tester, 'Add files');
    expect(
      find.text('notes.txt cannot be used here. This field takes .png.'),
      findsOneWidget,
    );
    await _tap(tester, 'Set reminder');
    expect(find.text('Remove the file that cannot be used.'), findsOneWidget);
    expect(h.requests, isEmpty);
    await tester.tap(find.bySemanticsLabel('Remove attachment notes.txt'));
    await _settle(tester);
    expect(find.text('notes.txt'), findsNothing);
  }, variant: _desktop);

  testWidgets('a refusal over the right to attach files says so and stays', (
    tester,
  ) async {
    await _open(tester, _form(), status: 403);
    await _tap(tester, 'Add files');
    await _tap(tester, 'Set reminder');
    expect(
      find.text(
        'Could not send the form: you may not attach files in this channel.',
      ),
      findsOneWidget,
    );
    expect(find.text('one.png'), findsOneWidget);
  }, variant: _desktop);

  testWidgets('a dropped file is added', (tester) async {
    final h = await _open(tester, _form());
    final zone = tester.widget<AppDropZone>(find.bySubtype<AppDropZone>());
    expect(zone.enabled, isTrue);
    zone.onDrop([
      DropItemFile.fromData(
        Uint8List.fromList([1, 2, 3, 4]),
        name: 'dropped.png',
        path: 'dropped.png',
        length: 4,
      ),
    ], Offset.zero);
    await _settle(tester);
    await _tap(tester, 'Set reminder');
    expect(h.requests.single['choices'], {
      'proof': ['up-dropped.png'],
    });
    await tester.pump(botFormTimeout + const Duration(seconds: 1));
  }, variant: _desktop);

  testWidgets('a phone offers its photos and its files, with no dropping', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    await _open(tester, _form(), width: 390);
    expect(find.text('Photos'), findsOneWidget);
    expect(find.text('Files'), findsOneWidget);
    await _tap(tester, 'Photos');
    expect(find.text('one.png'), findsOneWidget);
    expect(tester.takeException(), isNull);
    debugDefaultTargetPlatformOverride = null;
  });
}
