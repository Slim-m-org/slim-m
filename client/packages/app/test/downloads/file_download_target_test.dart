// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The desktop target writes beside the chosen file and renames when complete.
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/downloads/download_target_io.dart';

List<FileSystemEntity> _partFiles(Directory d) => d.existsSync()
    ? d.listSync().where((e) => e.path.endsWith('.part')).toList()
    : const [];

void main() {
  late Directory dir;
  late File chosen;
  late Directory parts;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('slimm-download-target');
    addTearDown(() => dir.delete(recursive: true));
    chosen = File('${dir.path}/out.bin');
    parts = Directory('${dir.path}/parts');
  });

  test('finish renames the finished file over the chosen name', () async {
    await chosen.writeAsBytes(const []);
    final target = await FileDownloadTarget.open(chosen, partDirectory: parts);
    await target.write([1, 2]);
    await target.write([3]);
    expect(await chosen.length(), 0, reason: 'nothing under the real name yet');

    expect(await target.finish(), isTrue);

    expect(await chosen.readAsBytes(), [1, 2, 3]);
    expect(_partFiles(parts), isEmpty);
  });

  test('an automatic name that was taken meanwhile is not replaced', () async {
    final target = await FileDownloadTarget.open(
      chosen,
      partDirectory: parts,
      autoNamed: true,
    );
    await target.write([1, 2]);
    await chosen.writeAsBytes(const [9]);

    await target.finish();

    expect(await chosen.readAsBytes(), [9]);
    expect(await File(target.savedPath).readAsBytes(), [1, 2]);
    expect(target.savedPath, '${dir.path}/out (2).bin');
  });

  test('a name the person picked is replaced as before', () async {
    await chosen.writeAsBytes(const [9]);
    final target = await FileDownloadTarget.open(chosen, partDirectory: parts);
    await target.write([1, 2]);

    await target.finish();

    expect(await chosen.readAsBytes(), [1, 2]);
  });

  test('discard removes the partial and the empty placeholder', () async {
    await chosen.writeAsBytes(const []);
    final target = await FileDownloadTarget.open(chosen, partDirectory: parts);
    await target.write([1]);

    await target.discard();

    expect(_partFiles(parts), isEmpty);
    expect(chosen.existsSync(), isFalse);
  });

  test('a failed download never touches a file that has content', () async {
    await chosen.writeAsBytes(const [9, 9]);
    final target = await FileDownloadTarget.open(chosen, partDirectory: parts);
    await target.write([1]);
    await target.discard();

    expect(await chosen.readAsBytes(), [9, 9]);
    expect(_partFiles(parts), isEmpty);
  });

  test('a close that throws does not skip the delete', () async {
    final target = await FileDownloadTarget.open(chosen, partDirectory: parts);
    await target.write([1]);
    await target.finish();
    await chosen.delete();
    await target.discard();

    expect(_partFiles(parts), isEmpty);
  });

  test('a write after a discard is refused, not silently dropped', () async {
    final target = await FileDownloadTarget.open(chosen, partDirectory: parts);
    await target.discard();
    expect(() => target.write([1]), throwsA(isA<FileSystemException>()));
  });

  test('partials stay out of the target folder while writing', () async {
    await chosen.writeAsBytes(const []);
    final target = await FileDownloadTarget.open(chosen, partDirectory: parts);
    await target.write([1]);
    expect(dir.listSync().whereType<File>().map((f) => f.path), [chosen.path]);
    expect(_partFiles(parts), hasLength(1));
    await target.discard();
  });

  test('two downloads of one name get two files and two partials', () async {
    final a = await freeDownloadFile(dir, 'a.png');
    final b = await freeDownloadFile(dir, 'a.png');
    expect(a.path, isNot(b.path));
    final ta = await FileDownloadTarget.open(a, partDirectory: parts);
    final tb = await FileDownloadTarget.open(b, partDirectory: parts);
    await ta.write([1]);
    await tb.write([2]);
    expect(_partFiles(parts), hasLength(2));
    await ta.finish();
    await tb.finish();
    expect(await a.readAsBytes(), [1]);
    expect(await b.readAsBytes(), [2]);
  });

  test('a reserved name leaves nothing on disk and frees on discard', () async {
    final a = await freeDownloadFile(dir, 'r.pdf');
    expect(a.existsSync(), isFalse, reason: 'a quit now must leave no file');
    expect((await freeDownloadFile(dir, 'r.pdf')).path, endsWith('r (2).pdf'));

    final target = await FileDownloadTarget.open(a, partDirectory: parts);
    await target.discard();

    expect((await freeDownloadFile(dir, 'r.pdf')).path, a.path);
  });

  test('discard waits for a write in flight and leaves no partial', () async {
    final target = await FileDownloadTarget.open(chosen, partDirectory: parts);
    final write = target.write(List.filled(4 << 20, 7));
    await target.discard();
    await write;
    expect(_partFiles(parts), isEmpty);
    expect(chosen.existsSync(), isFalse);
  });

  test('opening sweeps day-old partials and keeps fresh ones', () async {
    await parts.create(recursive: true);
    final old = File('${parts.path}/old.part')..writeAsBytesSync(const [1]);
    old.setLastModifiedSync(DateTime.now().subtract(const Duration(days: 3)));
    final fresh = File('${parts.path}/fresh.part')..writeAsBytesSync(const [1]);
    final target = await FileDownloadTarget.open(chosen, partDirectory: parts);
    expect(old.existsSync(), isFalse);
    expect(fresh.existsSync(), isTrue);
    await target.discard();
  });

  group('usableDownloadsDirectory', () {
    test('a sandbox never uses the host folder', () async {
      final found = await usableDownloadsDirectory(
        sandboxed: true,
        lookup: () async => dir,
      );
      expect(found, isNull);
    });

    test('a folder that exists and takes files is used', () async {
      final found = await usableDownloadsDirectory(
        sandboxed: false,
        lookup: () async => dir,
      );
      expect(found?.path, dir.path);
      expect(dir.listSync(), isEmpty, reason: 'the probe cleans up');
    });

    test(
      'a missing folder, or none at all, falls back to the picker',
      () async {
        for (final missing in [Directory('${dir.path}/nope'), null]) {
          final found = await usableDownloadsDirectory(
            sandboxed: false,
            lookup: () async => missing,
          );
          expect(found, isNull);
        }
      },
    );

    test('a read-only folder falls back to the picker', () async {
      final locked = Directory('${dir.path}/locked')..createSync();
      Process.runSync('chmod', ['500', locked.path]);
      addTearDown(() => Process.runSync('chmod', ['700', locked.path]));
      final found = await usableDownloadsDirectory(
        sandboxed: false,
        lookup: () async => locked,
      );
      expect(found, isNull);
    }, skip: Platform.isWindows);
  });

  group('inFlatpakSandbox', () {
    test('either the env var or the info file marks it', () {
      bool no(String _) => false;
      expect(inFlatpakSandbox(environment: {}, exists: no), isFalse);
      expect(
        inFlatpakSandbox(environment: {'FLATPAK_ID': 'x'}, exists: no),
        isTrue,
      );
      expect(
        inFlatpakSandbox(environment: {}, exists: (p) => p == '/.flatpak-info'),
        isTrue,
      );
    });
  });
}
