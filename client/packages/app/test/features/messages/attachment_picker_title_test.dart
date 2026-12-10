// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The title every attachment dialog is opened with.
library;

import 'package:file_picker/file_picker.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/messages/widgets/attachment_picker.dart';
import 'package:slimm_app/src/features/messages/widgets/system_photo_picker.dart';

class _Recorder extends FilePickerPlatform {
  final titles = <String?>[];

  @override
  Future<PlatformFile?> pickFile({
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
    return null;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  for (final source in AttachmentSource.values) {
    test('${source.name} opens with a title, not the plugin default', () async {
      final recorder = _Recorder();
      final previous = FilePickerPlatform.instance;
      FilePickerPlatform.instance = recorder;
      addTearDown(() => FilePickerPlatform.instance = previous);
      final container = ProviderContainer(
        overrides: [
          systemPhotoPickerAvailableProvider.overrideWithValue(false),
        ],
      );
      addTearDown(container.dispose);

      await container.read(attachmentPickerProvider(source))();

      expect(recorder.titles.single, isNotNull);
      expect(recorder.titles.single, isNotEmpty);
    });
  }
}
