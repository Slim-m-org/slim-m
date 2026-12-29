// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What a raw drop list turns into once [ComposerAttachmentDropTarget] is
/// reached, with no widget tree and no real drag event.
library;

import 'dart:io';
import 'dart:typed_data';

import 'package:desktop_drop/desktop_drop.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/composer/widgets/composer_attachments.dart';
import 'package:slimm_app/src/features/composer/providers/composer_attachment_drop.dart';
import 'package:slimm_app/src/features/channels/widgets/channel_attachment_drop_zone.dart';

/// A real staging behind the target, so what is staged and what is said are the composer's own.
class _FakeTarget {
  _FakeTarget() {
    addTearDown(staging.dispose);
  }

  final staging = AttachmentStagingController(
    upload: (_, filename, _) async => api.Attachment(
      id: filename,
      filename: filename,
      contentType: 'x',
      size: 1,
    ),
  );
  String? _error;

  List<String> get staged => [for (final a in staging.items) a.filename];
  String? get lastError => _error ?? staging.refusal;

  ComposerAttachmentDropTarget get value => ComposerAttachmentDropTarget(
    staging: staging,
    setError: (message) {
      if (message == null) staging.dismissRefusal();
      _error = message;
    },
  );
}

void main() {
  group('handleComposerDrop', () {
    test('a null target (no composer mounted) is a no-op', () async {
      await handleComposerDrop([], null);
    });

    test('stages a plain file through the target', () async {
      final fake = _FakeTarget();
      final file = DropItemFile.fromData(
        Uint8List.fromList([1, 2, 3]),
        path: 'holiday.png',
      );
      await handleComposerDrop([file], fake.value);
      expect(fake.staged, ['holiday.png']);
      expect(fake.lastError, isNull);
    });

    test('a folder is refused with a reason and never staged', () async {
      final fake = _FakeTarget();
      final folder = DropItemDirectory('/some/dir', const []);
      await handleComposerDrop([folder], fake.value);
      expect(fake.staged, isEmpty);
      expect(fake.lastError, isNotNull);
    });

    test(
      'a folder dropped alongside a real file still stages the file',
      () async {
        final fake = _FakeTarget();
        final folder = DropItemDirectory('/some/dir', const []);
        final file = DropItemFile.fromData(
          Uint8List.fromList([1]),
          path: 'ok.png',
        );
        await handleComposerDrop([folder, file], fake.value);
        expect(fake.staged, ['ok.png']);
        expect(
          fake.lastError,
          isNotNull,
          reason: 'the folder in the same drop was still refused',
        );
      },
    );

    test('multiple real files all stage', () async {
      final fake = _FakeTarget();
      final a = DropItemFile.fromData(Uint8List.fromList([1]), path: 'a.png');
      final b = DropItemFile.fromData(Uint8List.fromList([2]), path: 'b.png');
      await handleComposerDrop([a, b], fake.value);
      expect(fake.staged, ['a.png', 'b.png']);
    });

    group('as the Linux plugin delivers them', () {
      late Directory dir;
      setUp(() {
        dir = Directory.systemTemp.createTempSync('slimm-drop');
        addTearDown(() => dir.deleteSync(recursive: true));
      });

      test('a folder arriving as a plain file item is refused', () async {
        final fake = _FakeTarget();
        final ok = DropItemFile.fromData(
          Uint8List.fromList([1]),
          path: 'ok.png',
        );
        await handleComposerDrop([DropItemFile(dir.path), ok], fake.value);
        expect(fake.staged, ['ok.png']);
        expect(fake.lastError, contains('Folders'));
      });

      test('a dropped web address is refused, not thrown', () async {
        final fake = _FakeTarget();
        final ok = DropItemFile.fromData(
          Uint8List.fromList([1]),
          path: 'ok.png',
        );
        await handleComposerDrop([
          DropItemFile('https://example.com/a.png'),
          ok,
        ], fake.value);
        expect(fake.staged, ['ok.png']);
        expect(fake.lastError, isNotNull);
      });

      test('an item that fails to stage does not stop the rest', () async {
        final fake = _FakeTarget();
        final ok = DropItemFile.fromData(
          Uint8List.fromList([1]),
          path: 'ok.png',
        );
        final gone = DropItemFile('${dir.path}/missing.png');
        await handleComposerDrop([gone, ok], fake.value);
        expect(fake.staged, ['ok.png']);
        expect(fake.lastError, isNotNull);
      });
    });
  });
}
