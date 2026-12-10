// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Names the Windows display adapters and their drivers in the debug log, so
/// an encoder line can be read against the GPU and driver that produced it.
library;

import 'dart:io';

import 'package:slimm_api/api.dart' show AppLog, LogTag;
import 'package:slimm_platform/platform.dart'
    show hostSystemDescription, isWindowsHost;

typedef RegQuery =
    Future<ProcessResult> Function(String executable, List<String> arguments);

/// The registry class every display adapter's driver registers under.
const displayAdapterClassKey =
    r'HKLM\SYSTEM\CurrentControlSet\Control\Class'
    r'\{4d36e968-e325-11ce-bfc1-08002be10318}';

/// Adapter subkeys are numbered from 0000; a removed adapter can leave a gap.
const _adapterSlots = 6;

class GraphicsAdapter {
  const GraphicsAdapter({
    required this.name,
    this.driverVersion,
    this.driverDate,
    this.provider,
  });

  final String name;
  final String? driverVersion;
  final String? driverDate;
  final String? provider;

  String describe() {
    final driver = [
      if (driverVersion != null) 'driver $driverVersion',
      ?driverDate,
      if (provider != null) 'by $provider',
    ].join(', ');
    return driver.isEmpty ? name : '$name ($driver)';
  }
}

/// The adapter in one class subkey's `reg query` output, or null when the
/// subkey names no driver.
GraphicsAdapter? parseGraphicsAdapter(String regOutput) {
  String? value(String name) => RegExp(
    '^\\s+$name\\s+REG_SZ\\s+(.+?)\\s*\$',
    multiLine: true,
  ).firstMatch(regOutput)?.group(1);
  final name = value('DriverDesc');
  if (name == null) return null;
  return GraphicsAdapter(
    name: name,
    driverVersion: value('DriverVersion'),
    driverDate: value('DriverDate'),
    provider: value('ProviderName'),
  );
}

Future<List<GraphicsAdapter>> readWindowsGraphicsAdapters({
  RegQuery run = Process.run,
}) async {
  final adapters = <GraphicsAdapter>[];
  for (var slot = 0; slot < _adapterSlots; slot++) {
    final key = '$displayAdapterClassKey\\${'$slot'.padLeft(4, '0')}';
    final result = await run('reg', ['query', key]);
    if (result.exitCode != 0) continue;
    final adapter = parseGraphicsAdapter('${result.stdout}');
    if (adapter != null) adapters.add(adapter);
  }
  return adapters;
}

/// Logs the app version and the system it runs on, then the display adapters.
/// A bug report is read against these, so the debug log keeps them (see
/// `DebugLog.deviceFactPrefixes`).
Future<void> logDeviceFacts({
  required Future<String> Function() version,
  RegQuery run = Process.run,
}) async {
  try {
    AppLog.info(
      LogTag.platform,
      'Running: slim-m ${await version()} on $hostSystemDescription',
    );
  } on Object catch (error, stack) {
    AppLog.swallowed(
      LogTag.platform,
      'The app version could not be read for the debug log',
      error,
      stack,
    );
  }
  await logGraphicsAdapters(run: run);
}

/// Logs the display adapters once on Windows; a no-op everywhere else.
Future<void> logGraphicsAdapters({
  RegQuery run = Process.run,
  bool? windows,
}) async {
  if (!(windows ?? isWindowsHost)) return;
  try {
    final adapters = await readWindowsGraphicsAdapters(run: run);
    AppLog.info(
      LogTag.platform,
      adapters.isEmpty
          ? 'Graphics adapters: none found in the registry'
          : 'Graphics adapters: '
                '${adapters.map((a) => a.describe()).join('; ')}',
    );
  } on Object catch (error, stack) {
    AppLog.swallowed(
      LogTag.platform,
      'The graphics adapters could not be read',
      error,
      stack,
    );
  }
}
