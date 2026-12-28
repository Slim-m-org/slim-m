// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Installing a module from a package file, and saving one as a file
/// (decision 0090, section 9): the file is read here, checked and described by
/// the server, and goes through the same consent sheet as any unreviewed source.
library;

import 'dart:convert';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:slimm_api/api.dart' as api;

import '../../../../downloads/download_target.dart';
import '../../../../picker_defaults.dart';
import '../../../../providers/admin_providers.dart';
import '../../../../providers/providers.dart';
import '../../../../routing/routes.dart';
import '../../../../widgets/run_guarded.dart';
import '../../../composer/providers/slash_command.dart';
import '../../../modules/providers/app_launch.dart';
import '../../../modules/providers/module_panels.dart';
import '../../../modules/providers/code_block_runner.dart';
import 'dock_install_consent.dart';
import '../../../../picker_extensions.dart';

/// A package file the admin chose: its name and what it held.
class DockPackagePick {
  const DockPackagePick({required this.fileName, required this.bytes});
  final String fileName;
  final List<int> bytes;
}

/// Picks a module package; null when nothing was chosen.
typedef DockPackagePicker = Future<DockPackagePick?> Function();

/// Saves [bytes] as [fileName]; false when the admin dismissed the save step.
typedef DockPackageSaver =
    Future<bool> Function(String fileName, List<int> bytes);

/// Injectable because `file_picker` has no platform implementation under test.
final dockPackagePickerProvider = Provider<DockPackagePicker>(
  (ref) => _pickPackage,
);

final dockPackageSaverProvider = Provider<DockPackageSaver>(
  (ref) => _savePackage,
);

/// `FileType.custom`, not a media type: on iOS the latter opens only the Photos picker.
Future<DockPackagePick?> _pickPackage() async {
  final files = await pickFilesFromStartFolder(
    (start) => FilePicker.pickFiles(
      dialogTitle: 'Choose a package file',
      initialDirectory: start,
      type: FileType.custom,
      allowedExtensions: pickerExtensions(const ['json']),
    ),
  );
  final file = files.firstOrNull;
  if (file == null) return null;
  return DockPackagePick(fileName: file.name, bytes: await file.readAsBytes());
}

Future<bool> _savePackage(String fileName, List<int> bytes) async {
  final target = await openDownloadTarget(fileName);
  if (target == null) return false;
  await target.write(bytes);
  return target.finish();
}

/// The name an exported module is saved under.
String dockPackageFileName(String moduleId, String version) =>
    '$moduleId-$version.slimm-module.json';

/// Picks a file, shows what it asks for, and installs it once the admin agrees.
/// Failures land in the caller's persistent error state through [guard].
Future<void> installDockModuleFromFile(
  BuildContext context,
  Guard guard,
  void Function(String message) fail,
) async {
  final container = ProviderScope.containerOf(context, listen: false);
  final pick = await container.read(dockPackagePickerProvider)();
  if (pick == null || !context.mounted) return;
  final Map<String, dynamic> package;
  try {
    package = jsonDecode(utf8.decode(pick.bytes)) as Map<String, dynamic>;
  } on Object catch (error, stack) {
    api.AppLog.swallowed(
      api.LogTag.ui,
      'The picked file is not a module package; the user was told',
      error,
      stack,
    );
    fail('Could not read ${pick.fileName}. It is not a module file.');
    return;
  }
  api.DockManifest? manifest;
  final readable = await guard(
    whatFailed: 'read ${api.notForLog(pick.fileName)}',
    action: () async => manifest = await container
        .read(apiProvider)
        .previewDockPackage(package),
  );
  final found = manifest;
  if (!readable || found == null || !context.mounted) return;
  final agreed = await showDockInstallConsent(
    context,
    manifest: found,
    capabilities: newConsentCapabilities(found, null),
    verified: false,
    isUpdate: false,
  );
  if (!agreed || !context.mounted) return;
  final installed = await guard(
    whatFailed: 'install ${api.notForLog(found.name)}',
    action: () async {
      await container
          .read(apiProvider)
          .installDockPackage(
            package: package,
            version: found.version,
            approvedHostCapabilities: const [],
            reviewedDigest: found.reviewDigest,
          );
      container.invalidate(dockCatalogProvider);
      container.invalidate(modulePermissionsProvider);
      container.invalidate(codeBlockRunnerProvider);
      container.invalidate(slashCommandProvider);
      container.invalidate(appLaunchProvider);
      container.invalidate(modulePanelsProvider);
    },
  );
  if (!installed || !context.mounted) return;
  await context.push(
    Routes.adminDockModule(found.id, source: api.kFileDockSource),
  );
}

/// Saves an installed module as a package file.
Future<void> exportDockModuleToFile(
  BuildContext context,
  Guard guard,
  api.DockManifest manifest,
) async {
  final container = ProviderScope.containerOf(context, listen: false);
  await guard(
    whatFailed: 'export ${api.notForLog(manifest.name)}',
    action: () async {
      final package = await container
          .read(apiProvider)
          .exportDockModule(manifest.id);
      await container.read(dockPackageSaverProvider)(
        dockPackageFileName(manifest.id, manifest.version),
        utf8.encode(jsonEncode(package)),
      );
    },
  );
}
