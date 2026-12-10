// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_api/api.dart' show AppLog, LogRecord, LogSink;
import 'package:slimm_app/src/desktop/graphics_adapters.dart';

// What `reg query <class key>\0000` prints for an adapter, other values included.
const _nvidia = '''

HKEY_LOCAL_MACHINE\\SYSTEM\\CurrentControlSet\\Control\\Class\\{4d36e968-e325-11ce-bfc1-08002be10318}\\0000
    DriverDesc    REG_SZ    NVIDIA GeForce RTX 3060
    ProviderName    REG_SZ    NVIDIA
    DriverDateData    REG_BINARY    0080E2D4F1A2DA01
    DriverDate    REG_SZ    10-12-2026
    DriverVersion    REG_SZ    32.0.15.6094
    InfPath    REG_SZ    oem42.inf
    MatchingDeviceId    REG_SZ    PCI\\VEN_10DE&DEV_2504

''';

const _basic = '''
HKEY_LOCAL_MACHINE\\SYSTEM\\CurrentControlSet\\Control\\Class\\{4d36e968-e325-11ce-bfc1-08002be10318}\\0002
    DriverDesc    REG_SZ    Microsoft Basic Display Adapter
''';

ProcessResult _result(int code, String out) => ProcessResult(1, code, out, '');

void main() {
  test('an adapter key gives the name, driver version, date and provider', () {
    expect(
      parseGraphicsAdapter(_nvidia)!.describe(),
      'NVIDIA GeForce RTX 3060 (driver 32.0.15.6094, 10-12-2026, by NVIDIA)',
    );
  });

  test('an adapter with only a name is just the name', () {
    expect(
      parseGraphicsAdapter(_basic)!.describe(),
      'Microsoft Basic Display Adapter',
    );
  });

  test('a key that names no driver is not an adapter', () {
    expect(parseGraphicsAdapter('    InfPath    REG_SZ    x.inf\n'), isNull);
  });

  test(
    'every slot is asked, and a missing one does not stop the rest',
    () async {
      final asked = <String>[];
      final adapters = await readWindowsGraphicsAdapters(
        run: (executable, arguments) async {
          expect(executable, 'reg');
          expect(arguments.first, 'query');
          asked.add(arguments.last);
          if (arguments.last.endsWith(r'\0000')) return _result(0, _nvidia);
          if (arguments.last.endsWith(r'\0002')) return _result(0, _basic);
          return _result(1, '');
        },
      );
      expect(asked, hasLength(6));
      expect(asked.first, '$displayAdapterClassKey\\0000');
      expect(
        [for (final a in adapters) a.name],
        ['NVIDIA GeForce RTX 3060', 'Microsoft Basic Display Adapter'],
      );
    },
  );

  group('the log line', () {
    final records = <LogRecord>[];
    setUp(() {
      AppLog.install(_Records(records));
      // Earlier tests logged with no sink; install replays those.
      records.clear();
    });
    tearDown(() => AppLog.install(null));

    test('names every adapter on Windows', () async {
      await logGraphicsAdapters(
        windows: true,
        run: (_, arguments) async => arguments.last.endsWith(r'\0000')
            ? _result(0, _nvidia)
            : _result(1, ''),
      );
      expect(
        [for (final r in records) r.message],
        [
          'Graphics adapters: NVIDIA GeForce RTX 3060 '
              '(driver 32.0.15.6094, 10-12-2026, by NVIDIA)',
        ],
      );
    });

    test('the version and system come first', () async {
      await logDeviceFacts(
        version: () async => '0.149.3',
        run: (_, _) async => _result(1, ''),
      );
      expect(
        records.first.message,
        startsWith('Running: slim-m 0.149.3 on ${Platform.operatingSystem} '),
      );
    });

    test('a version that cannot be read does not stop the adapters', () async {
      await logDeviceFacts(
        version: () async => throw StateError('no package info'),
        run: (_, _) async => _result(1, ''),
      );
      expect(records.single.message, contains('version could not be read'));
    });

    test('asks nothing off Windows', () async {
      var asked = 0;
      await logGraphicsAdapters(
        windows: false,
        run: (_, _) async {
          asked++;
          return _result(1, '');
        },
      );
      expect(asked, 0);
      expect(records, isEmpty);
    });

    test('a reg that cannot start is logged, not thrown', () async {
      await logGraphicsAdapters(
        windows: true,
        run: (_, _) async => throw const ProcessException('reg', []),
      );
      expect(records.single.message, contains('could not be read'));
    });
  });
}

class _Records implements LogSink {
  _Records(this.records);

  final List<LogRecord> records;

  @override
  void write(LogRecord record) => records.add(record);
}
