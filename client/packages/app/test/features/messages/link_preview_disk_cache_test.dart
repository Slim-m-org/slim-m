// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A phone cold-starts (or iOS kills the process) between two looks at the same
/// chat: its link preview cards must come from disk, not be fetched again.
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:slimm_api/api.dart';
import 'package:slimm_app/src/features/messages/providers/attachment_bytes.dart';
import 'package:slimm_app/src/features/messages/providers/link_preview.dart';
import 'package:slimm_app/src/features/messages/providers/link_preview_store.dart';
import 'package:slimm_app/src/providers/disk_byte_cache.dart';
import 'package:slimm_app/src/providers/media_disk_caches.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_app/src/providers/server_info.dart';
import 'package:slimm_test_support/slimm_test_support.dart';

const _url = 'https://example.com/post';
const _token = 'tok';
final _image = Uint8List.fromList([1, 2, 3, 4]);

const _tokens = TokenPair(
  userId: 'u1',
  accessToken: 'a',
  refreshToken: 'r',
  accessExpiresAt: 9999999999999,
);

http.Response _preview(String title) => http.Response(
  jsonEncode({'url': _url, 'title': title, 'image_token': _token}),
  200,
  headers: {'content-type': 'application/json'},
);

http.Response _status(int status) => http.Response(
  jsonEncode({'error': 'nope'}),
  status,
  headers: {'content-type': 'application/json'},
);

/// A fake server whose [answer] decides each call and which records them.
class _Server {
  _Server(this.answer);

  http.Response Function(http.Request) answer;
  final paths = <String>[];

  Future<http.Response> handle(http.Request request) async {
    paths.add(request.url.path);
    return answer(request);
  }

  int get previewRequests => paths.where((p) => p == '/link-preview').length;
  int get imageRequests =>
      paths.where((p) => p.startsWith('/link-preview/image/')).length;
}

http.Response _serve(http.Request request, {String title = 'First title'}) =>
    request.url.path == '/link-preview'
    ? _preview(title)
    : http.Response.bytes(_image, 200);

late Directory _disk;
late DateTime _now;

/// One app launch: a fresh container (nothing in memory) over the same disk.
ProviderContainer _launch(_Server server) {
  final container = ProviderContainer(
    overrides: [
      sessionProvider.overrideWithValue(SessionStore(tokens: _tokens)),
      attachmentRetryDelaysProvider.overrideWithValue(const [Duration.zero]),
      linkPreviewClockProvider.overrideWithValue(() => _now),
      linkPreviewCacheProvider.overrideWithValue(
        DiskByteCache(
          dirName: 'link-previews',
          ceilingBytes: linkPreviewCacheBytes,
          directory: _disk,
        ),
      ),
      serverInfoProvider.overrideWith(
        (ref) => Future.value(
          const Version(
            name: 'slim-m',
            version: '0.30.0',
            protocol: 1,
            linkPreviewsEnabled: true,
          ),
        ),
      ),
      apiProvider.overrideWith(
        (ref) => testApi(server.handle, session: ref.watch(sessionProvider)),
      ),
    ],
  );
  addTearDown(container.dispose);
  return container;
}

/// Polls [condition] in real time; false when it never held, so the caller's
/// own expectation reports what was missing.
Future<bool> _until(
  bool Function() condition, {
  Duration timeout = const Duration(seconds: 5),
}) async {
  final deadline = DateTime.now().add(timeout);
  while (DateTime.now().isBefore(deadline)) {
    if (condition()) return true;
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
  return condition();
}

int _storedFiles() => Directory('${_disk.path}/link-previews').existsSync()
    ? Directory(
        '${_disk.path}/link-previews',
      ).listSync().where((e) => e.path.endsWith('.bin')).length
    : 0;

/// Looks at one card the way the transcript does: preview, then its thumbnail.
Future<LinkPreview?> _view(ProviderContainer container) async {
  container.listen(linkPreviewProvider(_url), (_, _) {});
  final preview = await container.read(linkPreviewProvider(_url).future);
  final token = preview?.imageToken;
  if (token != null) {
    container.listen(linkPreviewImageBytesProvider(token), (_, _) {});
    await container.read(linkPreviewImageBytesProvider(token).future);
  }
  // Let the unawaited disk writes land before the app "dies".
  await _until(() => _storedFiles() >= (token == null ? 1 : 2));
  return preview;
}

void main() {
  setUp(() {
    _disk = Directory.systemTemp.createTempSync('link-preview-disk-');
    _now = DateTime.utc(2026, 11, 30, 12);
    addTearDown(() => _disk.deleteSync(recursive: true));
  });

  test('a cold start shows the stored preview and thumbnail', () async {
    final first = _Server(_serve);
    await _view(_launch(first));
    expect(first.previewRequests, 1);
    expect(first.imageRequests, 1);

    final second = _Server(_serve);
    final container = _launch(second);
    final preview = await _view(container);

    expect(preview?.title, 'First title');
    expect(second.paths, isEmpty, reason: 'the phone refetched on launch');
    expect(
      await container.read(linkPreviewImageBytesProvider(_token).future),
      _image,
    );
  });

  test(
    'a day-old preview shows at once and is checked in the background',
    () async {
      await _view(_launch(_Server(_serve)));
      _now = _now.add(const Duration(hours: 25));

      final server = _Server((r) => _serve(r, title: 'Edited title'));
      final container = _launch(server);
      container.listen(linkPreviewProvider(_url), (_, _) {});
      final shown = await container.read(linkPreviewProvider(_url).future);
      expect(shown?.title, 'First title');

      expect(
        await _until(
          () =>
              container.read(linkPreviewProvider(_url)).value?.title ==
              'Edited title',
        ),
        isTrue,
        reason: 'the stale preview was never revalidated',
      );
      expect(server.previewRequests, 1);

      final next = _Server(_serve);
      final again = await _view(_launch(next));
      expect(again?.title, 'Edited title');
      expect(
        next.previewRequests,
        0,
        reason: 'the refreshed copy was not stored',
      );
    },
  );

  test('a failed background check keeps the stored preview', () async {
    await _view(_launch(_Server(_serve)));
    _now = _now.add(const Duration(hours: 25));

    final offline = _Server((_) => _status(503));
    final container = _launch(offline);
    container.listen(linkPreviewProvider(_url), (_, _) {});
    final shown = await container.read(linkPreviewProvider(_url).future);
    expect(await _until(() => offline.previewRequests >= 1), isTrue);

    expect(shown?.title, 'First title');
    expect(
      container.read(linkPreviewProvider(_url)).value?.title,
      'First title',
    );
    expect(container.read(linkPreviewProvider(_url)).hasError, isFalse);

    final later = await _view(_launch(_Server(_serve)));
    expect(later?.title, 'First title');
  });

  test('a link with no preview is not asked about again right away', () async {
    final first = _Server((_) => _status(404));
    expect(await _view(_launch(first)), isNull);
    expect(first.previewRequests, 1);

    _now = _now.add(const Duration(minutes: 5));
    final second = _Server((_) => _status(404));
    expect(await _view(_launch(second)), isNull);
    expect(second.previewRequests, 0);

    _now = _now.add(const Duration(minutes: 20));
    final third = _Server((_) => _status(404));
    expect(await _view(_launch(third)), isNull);
    expect(third.previewRequests, 1, reason: 'a miss must expire');
  });

  test('a failed fetch is never stored as "no preview"', () async {
    final broken = _Server((_) => _status(500));
    final container = _launch(broken);
    container.listen(linkPreviewProvider(_url), (_, _) {});
    await expectLater(
      container.read(linkPreviewProvider(_url).future),
      throwsA(isA<ServerException>()),
    );

    final recovered = _Server(_serve);
    final preview = await _view(_launch(recovered));
    expect(preview?.title, 'First title');
  });

  test(
    'a stale thumbnail token refetches the preview past the disk copy',
    () async {
      await _view(_launch(_Server(_serve)));

      final server = _Server((r) => _serve(r, title: 'Moved on'));
      final container = _launch(server);
      container.read(refreshedStalePreviewsProvider).add(_url);
      final preview = await _view(container);

      expect(preview?.title, 'Moved on');
      expect(server.previewRequests, 1);
    },
  );
}
