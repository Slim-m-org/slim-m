// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Send pressed while a file still uploads goes out on its own once the
/// upload finishes; without a press the finished file just stays staged.
library;

import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/composer/widgets/composer.dart';
import 'package:slimm_app/src/features/composer/widgets/composer_attachments.dart';

import 'composer_harness.dart';

api.Attachment _done(String name) => api.Attachment(
  id: 'a-$name',
  filename: name,
  contentType: 'image/png',
  size: 4,
);

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test(
    'a queued send waits for the upload, then goes out with its ids',
    () async {
      final uploads = <Completer<api.Attachment>>[];
      final staging = AttachmentStagingController(
        upload: (body, filename, report) {
          final c = Completer<api.Attachment>();
          uploads.add(c);
          return c.future;
        },
      );
      addTearDown(staging.dispose);
      final sent = <List<String>>[];
      await staging.stage(Uint8List(4), 'a.png');

      staging.queueSend((s) async => sent.add(s.ids));
      await Future<void>.delayed(Duration.zero);
      expect(sent, isEmpty);
      expect(staging.hasQueuedSend, isTrue);

      uploads.single.complete(_done('a.png'));
      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);

      expect(sent, [
        ['a-a.png'],
      ]);
      expect(staging.hasQueuedSend, isFalse);
      expect(staging.isEmpty, isTrue);
    },
  );

  test('the keep-alive hold lasts until the queued send has gone', () async {
    final upload = Completer<api.Attachment>();
    final events = <String>[];
    final staging = AttachmentStagingController(
      upload: (body, filename, report) => upload.future,
      holdKeepAlive: () {
        events.add('hold');
        return () => events.add('release');
      },
    );
    addTearDown(staging.dispose);
    final sending = Completer<void>();
    await staging.stage(Uint8List(4), 'a.png');

    staging.queueSend((s) {
      events.add('send');
      return sending.future;
    });
    upload.complete(_done('a.png'));
    await Future<void>.delayed(Duration.zero);
    await Future<void>.delayed(Duration.zero);
    expect(events, ['hold', 'send']);

    sending.complete();
    await Future<void>.delayed(Duration.zero);
    expect(events, ['hold', 'send', 'release']);
  });

  test('a failed upload holds the queued send until it is retried', () async {
    final results = [Completer<api.Attachment>(), Completer<api.Attachment>()];
    var call = 0;
    final staging = AttachmentStagingController(
      upload: (body, filename, report) => results[call++].future,
    );
    addTearDown(staging.dispose);
    final sent = <List<String>>[];
    await staging.stage(Uint8List(4), 'a.png');
    staging.queueSend((s) async => sent.add(s.ids));

    results[0].completeError(const api.ServerException('boom', 500));
    await Future<void>.delayed(Duration.zero);
    await Future<void>.delayed(Duration.zero);
    expect(sent, isEmpty);

    staging.retry(staging.items.single.localId);
    results[1].complete(_done('a.png'));
    await Future<void>.delayed(Duration.zero);
    await Future<void>.delayed(Duration.zero);
    expect(sent.single, ['a-a.png']);
  });

  test(
    'a failed upload lets go of the hold and a retry takes it again',
    () async {
      final results = [
        Completer<api.Attachment>(),
        Completer<api.Attachment>(),
      ];
      var call = 0;
      final events = <String>[];
      final staging = AttachmentStagingController(
        upload: (body, filename, report) => results[call++].future,
        holdKeepAlive: () {
          events.add('hold');
          return () => events.add('release');
        },
      );
      addTearDown(staging.dispose);
      await staging.stage(Uint8List(4), 'a.png');
      staging.queueSend((s) async {});

      results[0].completeError(const api.ServerException('boom', 500));
      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);
      expect(events, ['hold', 'release']);

      staging.retry(staging.items.single.localId);
      expect(events, ['hold', 'release', 'hold']);
      results[1].complete(_done('a.png'));
      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);
      expect(events, ['hold', 'release', 'hold', 'release']);
    },
  );

  test(
    'removing every file it waited for hands the text back unsent',
    () async {
      final upload = Completer<api.Attachment>();
      final staging = AttachmentStagingController(
        upload: (body, filename, report) => upload.future,
      );
      addTearDown(staging.dispose);
      final seen = <StagedSend>[];
      await staging.stage(Uint8List(4), 'a.png');
      staging.queueSend((s) async => seen.add(s));

      staging.remove(staging.items.single.localId);
      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);

      expect(seen.single.dropped, isTrue);
      expect(seen.single.ids, isEmpty);
      expect(staging.hasQueuedSend, isFalse);
    },
  );

  test('a file added while waiting is left for the next message', () async {
    final uploads = <Completer<api.Attachment>>[];
    final staging = AttachmentStagingController(
      upload: (body, filename, report) {
        final c = Completer<api.Attachment>();
        uploads.add(c);
        return c.future;
      },
    );
    addTearDown(staging.dispose);
    final sent = <List<String>>[];
    await staging.stage(Uint8List(4), 'a.png');
    staging.queueSend((s) async => sent.add(s.ids));
    await staging.stage(Uint8List(4), 'b.png');

    uploads[0].complete(_done('a.png'));
    await Future<void>.delayed(Duration.zero);
    await Future<void>.delayed(Duration.zero);

    expect(sent, [
      ['a-a.png'],
    ]);
    expect(staging.items.single.filename, 'b.png');
  });

  test('a later file that finishes first stays for the next message', () async {
    final uploads = <Completer<api.Attachment>>[];
    final staging = AttachmentStagingController(
      upload: (body, filename, report) {
        final c = Completer<api.Attachment>();
        uploads.add(c);
        return c.future;
      },
    );
    addTearDown(staging.dispose);
    final sent = <List<String>>[];
    await staging.stage(Uint8List(4), 'a.png');
    staging.queueSend((s) async => sent.add(s.ids));
    await staging.stage(Uint8List(4), 'b.png');

    uploads[1].complete(_done('b.png'));
    await pumpEventQueue();
    expect(sent, isEmpty);
    uploads[0].complete(_done('a.png'));
    await pumpEventQueue();

    expect(sent, [
      ['a-a.png'],
    ]);
    expect(staging.readyIds, ['a-b.png']);
  });

  testWidgets('Send mid-upload takes the text now and sends after the upload', (
    tester,
  ) async {
    final upload = Completer<api.Attachment>();
    final staging = AttachmentStagingController(
      upload: (body, filename, report) => upload.future,
    );
    addTearDown(staging.dispose);
    final controller = TextEditingController(text: 'look at this');
    addTearDown(controller.dispose);
    final sends = Sends();
    final queued = <String>[];
    tester.view.physicalSize = const Size(1000, 600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      composerHarness(
        controller: controller,
        sends: sends,
        platform: TargetPlatform.linux,
        extraOverrides: [
          attachmentStagingProvider.overrideWith((ref, id) => staging),
        ],
        onQueueSend: () {
          queued.add(controller.text);
          controller.clear();
          return (s) async => sends(s);
        },
      ),
    );
    await tester.pump();
    await staging.stage(Uint8List(4), 'a.png');
    await tester.pump(const Duration(milliseconds: 500));

    await tester.tap(find.byTooltip('Send message'));
    await tester.pump();

    expect(queued, ['look at this']);
    expect(controller.text, isEmpty);
    expect(sends.count, 0);

    upload.complete(_done('a.png'));
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pump(const Duration(milliseconds: 500));
    expect(sends.count, 1);
    expect(sends.ids, ['a-a.png']);
    expect(find.byWidgetPredicate((w) => w is Composer), findsOneWidget);
  });

  test('a finished upload that was never sent stays staged', () async {
    final staging = AttachmentStagingController(
      upload: (body, filename, report) async => _done(filename),
    );
    addTearDown(staging.dispose);
    await staging.stage(Uint8List(4), 'a.png');
    await Future<void>.delayed(Duration.zero);
    await Future<void>.delayed(Duration.zero);
    expect(staging.readyIds, ['a-a.png']);
  });
}
