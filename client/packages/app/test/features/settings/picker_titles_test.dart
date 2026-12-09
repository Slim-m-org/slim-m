// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Every other file dialog opens with a title, like the attachment ones.
library;

import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/messages/widgets/image_export.dart';
import 'package:slimm_app/src/features/settings/providers/theme_file_io.dart';
import 'package:slimm_app/src/features/settings/screens/admin/dock_file_install.dart';
import 'package:slimm_app/src/features/settings/screens/admin/emoji_intake.dart';
import 'package:slimm_app/src/features/settings/screens/admin/soundboard_intake.dart';

class _Recorder extends FilePickerPlatform {
  final titles = <String?>[];

  @override
  Future<List<PlatformFile>> pickFiles({
    String? dialogTitle,
    String? initialDirectory,
    FileType type = FileType.any,
    List<String>? allowedExtensions,
    void Function(FilePickerStatus)? onFileLoading,
    int compressionQuality = 0,
    AndroidOptions androidOptions = const AndroidOptions(),
    DarwinOptions darwinOptions = const DarwinOptions(),
    WindowsOptions windowsOptions = const WindowsOptions(),
    LinuxOptions linuxOptions = const LinuxOptions(),
    WebOptions webOptions = const WebOptions(),
  }) async {
    titles.add(dialogTitle);
    return const [];
  }

  @override
  Future<Uri?> saveFile({
    required String fileName,
    required Uint8List bytes,
    required String mimeType,
    String? dialogTitle,
    String? initialDirectory,
    void Function(FilePickerStatus)? onFileSaving,
    WindowsOptions windowsOptions = const WindowsOptions(),
    LinuxOptions linuxOptions = const LinuxOptions(),
    WebOptions webOptions = const WebOptions(),
  }) async {
    titles.add(dialogTitle);
    return null;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _Recorder recorder;
  late ProviderContainer container;

  setUp(() {
    recorder = _Recorder();
    final previous = FilePickerPlatform.instance;
    FilePickerPlatform.instance = recorder;
    addTearDown(() => FilePickerPlatform.instance = previous);
    container = ProviderContainer();
    addTearDown(container.dispose);
  });

  void expectTitled() {
    expect(recorder.titles.single, isNotNull);
    expect(recorder.titles.single, isNotEmpty);
  }

  test('the emoji picker has a title', () async {
    await container.read(emojiFilesPickerProvider)();
    expectTitled();
  });

  test('the sound picker has a title', () async {
    await container.read(soundClipPickerProvider)();
    expectTitled();
  });

  test('the theme file picker has a title', () async {
    await container.read(themeFilePickerProvider)();
    expectTitled();
  });

  test('the dock package picker has a title', () async {
    await container.read(dockPackagePickerProvider)();
    expectTitled();
  });

  test('saving an image has a title', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    await const PlatformImageExporter().save(
      Uint8List.fromList(const [1]),
      filename: 'a.png',
    );
    expectTitled();
  });
}
