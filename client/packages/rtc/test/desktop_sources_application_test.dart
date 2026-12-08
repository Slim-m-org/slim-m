// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_rtc/rtc.dart';

const _channel = MethodChannel('FlutterWebRTC.Method');

Map<String, Object> _source(String id, String name, String type) => {
      'id': id,
      'name': name,
      'type': type,
      'thumbnailSize': {'width': 0, 'height': 0},
    };

List<Object?> _mockPlugin() {
  final requested = <Object?>[];
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(_channel, (call) async {
    if (call.method != 'getDesktopSources') return null;
    final args = call.arguments as Map<Object?, Object?>;
    requested.addAll(args['types'] as List<Object?>);
    return {
      'sources': [
        _source('300', 'Notes - Notepad', 'window'),
        _source('app:4242', 'Notepad (2 windows)', 'application'),
        _source('0', 'Screen 1', 'screen'),
      ],
    };
  });
  addTearDown(() => messenger.setMockMethodCallHandler(_channel, null));
  return requested;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('on windows an application is listed between screens and windows',
      () async {
    final requested = _mockPlugin();
    final sources =
        await const WebrtcDesktopSources(isLinux: false, isWindows: true)
            .list();

    expect(requested, contains('application'));
    expect(
      [for (final s in sources) s.id],
      ['0', 'app:4242', '300'],
    );
    final app = sources[1];
    expect(app.isApplication, isTrue);
    expect(app.isWindow, isFalse);
    expect(app.name, 'Notepad (2 windows)');
  });

  test('elsewhere the plugin is never asked for applications', () async {
    final requested = _mockPlugin();
    await const WebrtcDesktopSources(isLinux: false, isWindows: false).list();
    await const WebrtcDesktopSources(isLinux: true, isWindows: false).list();

    expect(requested, isNot(contains('application')));
  });
}
