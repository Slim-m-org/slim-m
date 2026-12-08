// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:slimm_app/src/desktop/previous_crash.dart';

// The text windows/runner/test/crash_record_test.cpp expects the runner to write.
const _inModule =
    'code=0xC0000005\nmodule=libwebrtc.dll\noffset=0x1A2B3C\nthread=1234\n'
    'time=2026-12-08T07:03:00Z\nversion=0.148.0\n';

void main() {
  group('describeCrashRecord', () {
    test('names the code, module, offset, thread, time and version', () {
      expect(
        describeCrashRecord(_inModule, dumpPath: r'C:\x\last-crash.dmp'),
        'The previous run crashed: exception 0xC0000005 (access violation) '
        'in libwebrtc.dll+0x1A2B3C (thread 1234) at 2026-12-08T07:03:00Z, '
        'version 0.148.0',
      );
    });

    test('points at the dump only when the record says it was written', () {
      expect(
        describeCrashRecord(
          '${_inModule}dump=last-crash.dmp\n',
          dumpPath: r'C:\x\last-crash.dmp',
        ),
        endsWith(r'; minidump: C:\x\last-crash.dmp'),
      );
    });

    test('gives the raw address of a crash outside every module', () {
      expect(
        describeCrashRecord(
          'code=0xE0000001\naddress=0x7FF612340000\nthread=9\n'
          'time=2026-12-08T07:03:00Z\n',
          dumpPath: 'unused',
        ),
        'The previous run crashed: exception 0xE0000001 (abort) at address '
        '0x7FF612340000 (thread 9) at 2026-12-08T07:03:00Z',
      );
    });

    test('an unknown code is shown without a name', () {
      expect(
        describeCrashRecord(
          'code=0xC0000409\naddress=0x10\nthread=1\ntime=t\n',
          dumpPath: 'unused',
        ),
        startsWith('The previous run crashed: exception 0xC0000409 at'),
      );
    });

    test('a record cut off before its code reports nothing', () {
      expect(describeCrashRecord('', dumpPath: 'unused'), isNull);
      expect(describeCrashRecord('code=zz\n', dumpPath: 'unused'), isNull);
    });
  });

  group('takePreviousCrash', () {
    late Directory root;

    setUp(() {
      root = Directory.systemTemp.createTempSync('slimm-previous-crash-');
      addTearDown(() => root.deleteSync(recursive: true));
    });

    File named(String name) => File(p.join(root.path, name));

    test('reports a crash once and keeps the dump', () {
      named(CrashRecordNames.record).writeAsStringSync(_inModule);
      named(CrashRecordNames.dump).writeAsStringSync('MDMP');

      expect(takePreviousCrash(root), startsWith('The previous run crashed'));
      expect(takePreviousCrash(root), isNull);
      expect(named(CrashRecordNames.record).existsSync(), isFalse);
      expect(named(CrashRecordNames.reported).readAsStringSync(), _inModule);
      expect(named(CrashRecordNames.dump).existsSync(), isTrue);
    });

    test('a later crash replaces the record reported before it', () {
      named(CrashRecordNames.reported).writeAsStringSync('old');
      named(CrashRecordNames.record).writeAsStringSync(_inModule);

      expect(takePreviousCrash(root), isNotNull);
      expect(named(CrashRecordNames.reported).readAsStringSync(), _inModule);
    });

    test('nothing recorded reports nothing', () {
      expect(takePreviousCrash(root), isNull);
    });
  });
}
