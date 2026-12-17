// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Opening a file the app has just saved, or the folder it went to.
///
/// [launchUrl] runs whatever a path points at, so a downloaded program must
/// never be opened from one click: those only get "Show in folder".
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';

import '../external_link.dart' show ExternalUrlLauncher;

/// What opens a saved file or folder; tests replace it.
final savedFileLauncherProvider = Provider<ExternalUrlLauncher>(
  (ref) =>
      (url, {mode = LaunchMode.platformDefault}) => launchUrl(url, mode: mode),
);

/// Extensions that run code or install something when opened.
const _runnableExtensions = {
  'exe',
  'msi',
  'bat',
  'cmd',
  'com',
  'scr',
  'ps1',
  'vbs',
  'vbe',
  'js',
  'jse',
  'wsf',
  'jar',
  'sh',
  'app',
  'command',
  'desktop',
  'lnk',
  'appimage',
  'dmg',
  'pkg',
  'deb',
  'rpm',
  'apk',
  'reg',
  'hta',
  'cpl',
  'run',
  'bin',
  'py',
  'pl',
};

/// Whether opening [path] from one tap is safe: anything that could run is not.
bool safeToOpenSaved(String path) {
  final name = path.split(RegExp(r'[\\/]')).last;
  final dot = name.lastIndexOf('.');
  if (dot <= 0) return false;
  return !_runnableExtensions.contains(name.substring(dot + 1).toLowerCase());
}

/// The folder [path] sits in, as the platform writes it.
String folderOf(String path) {
  final cut = path.lastIndexOf(RegExp(r'[\\/]'));
  return cut <= 0 ? path : path.substring(0, cut);
}

Future<void> openSavedFile(ExternalUrlLauncher launcher, String path) async {
  if (!safeToOpenSaved(path)) return;
  await launcher(Uri.file(path), mode: LaunchMode.externalApplication);
}

Future<void> showSavedFolder(ExternalUrlLauncher launcher, String path) =>
    launcher(
      Uri.directory(folderOf(path)),
      mode: LaunchMode.externalApplication,
    );
