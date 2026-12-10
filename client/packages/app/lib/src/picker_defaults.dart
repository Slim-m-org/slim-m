// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Where a native file dialog opens before the user has picked anything.
library;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';
import 'package:slimm_api/api.dart' show AppLog, LogTag;
import 'package:slimm_platform/platform.dart' show isWindowsHost;

/// Gives the first successful pick of a process a starting folder.
///
/// On Windows a dialog with no folder opens in the working directory, which is the install folder; after one pick it remembers where the user was, so the folder is only passed until then.
class FirstPickDirectory {
  FirstPickDirectory({required this.enabled, required this.lookup});

  final bool enabled;
  final Future<String?> Function() lookup;
  bool _picked = false;

  /// Runs [pick] with the starting folder, or null once a pick has landed.
  Future<T?> run<T>(Future<T?> Function(String? initialDirectory) pick) async {
    if (!enabled || _picked) return pick(null);
    String? start;
    try {
      start = await lookup();
    } on Object catch (error, stack) {
      AppLog.swallowed(
        LogTag.platform,
        'No start folder for the file dialog',
        error,
        stack,
      );
      start = null;
    }
    final result = await pick(start);
    if (result != null) _picked = true;
    return result;
  }
}

Future<String?> _downloadsPath() async =>
    kIsWeb ? null : (await getDownloadsDirectory())?.path;

final _firstPick = FirstPickDirectory(
  enabled: isWindowsHost,
  lookup: _downloadsPath,
);

/// [FirstPickDirectory.run] for the whole app, so every dialog shares one "has the user picked yet".
Future<T?> pickFromStartFolder<T>(
  Future<T?> Function(String? initialDirectory) pick,
) => _firstPick.run(pick);

/// [pickFromStartFolder] for a multi-file dialog; a cancelled one is empty and does not count as a pick.
Future<List<PlatformFile>> pickFilesFromStartFolder(
  Future<List<PlatformFile>> Function(String? initialDirectory) pick,
) async =>
    await pickFromStartFolder<List<PlatformFile>>((start) async {
      final files = await pick(start);
      return files.isEmpty ? null : files;
    }) ??
    const [];
