// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Opening a file the app has just saved, or the folder it went to.
///
/// [launchUrl] runs whatever a path points at, so only a file known to just
/// display is opened from one click: the rest only get "Show in folder".
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';

import '../external_link.dart' show ExternalUrlLauncher;

/// What opens a saved file or folder; tests replace it.
final savedFileLauncherProvider = Provider<ExternalUrlLauncher>(
  (ref) =>
      (url, {mode = LaunchMode.platformDefault}) => launchUrl(url, mode: mode),
);

/// Extensions of files that only display: pictures, sound, video, text and documents without macros.
/// Everything else, a program or a type this list has never heard of, only gets "Show in folder".
const _passiveExtensions = {
  'png',
  'jpg',
  'jpeg',
  'gif',
  'webp',
  'bmp',
  'heic',
  'heif',
  'avif',
  'tif',
  'tiff',
  'mp3',
  'wav',
  'ogg',
  'oga',
  'opus',
  'flac',
  'm4a',
  'aac',
  'mp4',
  'm4v',
  'mov',
  'webm',
  'mkv',
  'avi',
  'ogv',
  'pdf',
  'txt',
  'md',
  'rtf',
  'csv',
  'log',
  'docx',
  'xlsx',
  'pptx',
  'odt',
  'ods',
  'odp',
};

/// Whether opening [path] from one tap is safe: only a type known to just display is.
bool safeToOpenSaved(String path) {
  final name = path.split(RegExp(r'[\\/]')).last;
  final dot = name.lastIndexOf('.');
  if (dot <= 0) return false;
  return _passiveExtensions.contains(name.substring(dot + 1).toLowerCase());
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
