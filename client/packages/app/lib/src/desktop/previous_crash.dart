// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Reports, on the next launch, the crash the Windows runner recorded in
/// `windows/runner/crash_handler.cpp`, since a native crash leaves nothing in
/// the debug log.
library;

import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:slimm_api/api.dart' show AppLog, LogTag;
import 'package:slimm_platform/platform.dart' show isWindowsHost;

import 'self_update/windows_adopt.dart' show defaultWindowsLayoutRoot;

/// The files the runner's crash handler writes, beside the update layout.
abstract final class CrashRecordNames {
  static const record = 'last-crash.txt';
  static const reported = 'last-crash.reported.txt';
  static const dump = 'last-crash.dmp';
}

const _knownCodes = {
  0xC0000005: 'access violation',
  0xC00000FD: 'stack overflow',
  0xC0000094: 'integer divide by zero',
  0xC000001D: 'illegal instruction',
  0x80000003: 'breakpoint',
  0xE06D7363: 'C++ exception',
  0xE0000001: 'abort',
  0xE0000002: 'invalid CRT parameter',
};

/// The log line for a crash record's [contents], or null when it holds no
/// exception code. [dumpPath] is named only when the record says it was written.
String? describeCrashRecord(String contents, {required String dumpPath}) {
  final fields = <String, String>{};
  for (final line in contents.split('\n')) {
    final at = line.indexOf('=');
    if (at > 0) fields[line.substring(0, at)] = line.substring(at + 1).trim();
  }
  final code = int.tryParse(
    fields['code']?.replaceFirst('0x', '') ?? '',
    radix: 16,
  );
  if (code == null) return null;
  final hexCode = '0x${code.toRadixString(16).toUpperCase().padLeft(8, '0')}';
  final name = _knownCodes[code];
  final module = fields['module'];
  final where = module != null
      ? 'in $module+${fields['offset']}'
      : 'at address ${fields['address']}';
  final version = fields['version'];
  return [
    'The previous run crashed: exception $hexCode',
    if (name != null) ' ($name)',
    ' $where (thread ${fields['thread']}) at ${fields['time']}',
    if (version != null) ', version $version',
    if (fields.containsKey('dump')) '; minidump: $dumpPath',
  ].join();
}

/// The line for the crash recorded under [root] since the last call, or null.
/// The record is renamed so the crash is reported once; the dump stays.
String? takePreviousCrash(Directory root) {
  final record = File(p.join(root.path, CrashRecordNames.record));
  if (!record.existsSync()) return null;
  final contents = const Utf8Decoder(
    allowMalformed: true,
  ).convert(record.readAsBytesSync());
  final reported = File(p.join(root.path, CrashRecordNames.reported));
  if (reported.existsSync()) reported.deleteSync();
  record.renameSync(reported.path);
  return describeCrashRecord(
    contents,
    dumpPath: p.join(root.path, CrashRecordNames.dump),
  );
}

/// Logs the previous run's crash on Windows; a no-op everywhere else.
void reportPreviousCrash() {
  if (!isWindowsHost) return;
  final root = defaultWindowsLayoutRoot();
  if (root == null) return;
  try {
    final line = takePreviousCrash(root);
    if (line != null) AppLog.error(LogTag.platform, line);
  } on FileSystemException catch (error, stack) {
    AppLog.swallowed(
      LogTag.platform,
      'The previous run left a crash record that could not be read',
      error,
      stack,
    );
  }
}
