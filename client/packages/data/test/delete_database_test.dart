// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A database goes only once nothing has it open, and only a file this app named is ever offered for deletion.
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_data/data.dart';
import 'package:slimm_data/src/connection/database_file_claim_native.dart';

const _mine = 'slimm-0193f2c4-7a10-7b3e-9f00-0123456789ab.sqlite';
const _other = 'slimm-0193f2c4-7a10-7b3e-9f00-ba9876543210.sqlite';

/// Another running copy of the app: locks the marker the way [argument] says and waits to be closed.
const _otherCopy = '''
import 'dart:io';

Future<void> main(List<String> args) async {
  final marker = await File(args[0]).open(mode: FileMode.append);
  try {
    await marker.lock(args[1] == 'shared' ? FileLock.shared : FileLock.exclusive);
    print('locked');
  } on FileSystemException {
    print('refused');
  }
  await stdin.first;
}
''';

void main() {
  late Directory dir;

  setUp(
      () async => dir = await Directory.systemTemp.createTemp('slimm-delete'));
  tearDown(() => dir.delete(recursive: true));

  File at(String name) => File('${dir.path}/$name');

  Future<void> write(String name, {bool old = true}) async {
    await at(name).writeAsString('x');
    if (old) {
      await at(name)
          .setLastModified(DateTime.now().subtract(const Duration(days: 3)));
    }
  }

  Set<String> left() =>
      {for (final f in dir.listSync()) f.uri.pathSegments.last};

  Future<(Process, String)> otherCopy(String lock) async {
    final script = at('other_copy.dart')..writeAsStringSync(_otherCopy);
    final root = Platform.environment['FLUTTER_ROOT']!;
    final copy = await Process.start('$root/bin/cache/dart-sdk/bin/dart', [
      script.path,
      openMarkerOf(at(_mine)).path,
      lock,
    ]);
    addTearDown(copy.kill);
    final said = await copy.stdout
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .first;
    return (copy, said);
  }

  test('a delete takes everything kept beside the file and nothing else',
      () async {
    for (final suffix in [
      '',
      '-wal',
      '-shm',
      '-journal',
      '.lock',
      '.corrupt'
    ]) {
      await write('$_mine$suffix');
    }
    await write(_other);
    await write('slimm.sqlite');

    await deleteSlimmDatabase(fileName: _mine, directoryPath: dir.path);

    expect(left(), {_other, 'slimm.sqlite'});
  });

  test('a file this app has open is left until it is released', () async {
    await write(_mine);
    final hold = holdDatabase(_mine, claim: (_) async => () async {});
    final second = holdDatabase(_mine, claim: (_) async => () async {});
    final delete =
        deleteSlimmDatabase(fileName: _mine, directoryPath: dir.path);
    await expectLater(delete, throwsA(isA<DatabaseInUseElsewhere>()));

    var released = false;
    final free = databaseReleased(_mine).then((_) => released = true);
    await hold.release();
    await hold.release();
    await pumpEventQueue();
    expect(released, isFalse, reason: 'the second one still has it');
    await second.release();
    await free;

    await deleteSlimmDatabase(fileName: _mine, directoryPath: dir.path);
    expect(left(), isEmpty);
  });

  test('a file another running copy has open is not deleted', () async {
    await write(_mine);
    final (copy, said) = await otherCopy('shared');
    expect(said, 'locked');

    await expectLater(
      deleteSlimmDatabase(fileName: _mine, directoryPath: dir.path),
      throwsA(isA<DatabaseInUseElsewhere>()),
    );
    expect(left(), contains(_mine));

    copy.kill();
    await copy.exitCode;
    await deleteSlimmDatabase(fileName: _mine, directoryPath: dir.path);
    expect(left(), isNot(contains(_mine)));
  });

  test('other copies can tell this one has a file open', () async {
    final hold = holdDatabase(
      _mine,
      claim: (name) => claimDatabaseFile(name, directoryPath: dir.path),
    );
    await hold.ready;
    expect((await otherCopy('exclusive')).$2, 'refused');
    await hold.release();
    expect((await otherCopy('exclusive')).$2, 'locked');
  });

  test('a sweep is only ever offered old files the app itself named', () async {
    await write(_mine);
    await write(_other, old: false);
    for (final name in [
      'slimm.sqlite',
      'slimm-backup.sqlite',
      '$_mine.corrupt',
      '$_mine.lock',
      'copy of $_mine',
      _mine.toUpperCase(),
      'notes.sqlite',
    ]) {
      await write(name);
    }
    await Directory('${dir.path}/${_mine.replaceFirst('0193', '0194')}')
        .create();

    expect(await generatedDatabaseFiles(directoryPath: dir.path), [_mine]);
  });
}
