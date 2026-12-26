// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Sending an export of Slack in parts, and what a lost connection does to it.
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:slimm_api/api.dart';
import 'package:slimm_test_support/slimm_test_support.dart';
import 'package:test/test.dart';

const _size = 100;
final _file = Uint8List.fromList(List.generate(_size, (i) => i));

Map<String, Object?> _import(int received, {String state = 'waiting'}) => {
      'id': 'i1',
      'state': state,
      'phase': 'agreement',
      'origin': 'slack',
      'bot_name': '',
      'space': '',
      'options': <String, Object?>{},
      'progress': {
        'channels': 0,
        'channels_done': 0,
        'messages': 0,
        'messages_expected': 0,
        'files_waiting': 0,
        'files_failed': 0,
      },
      'created_at': 10,
      'export': {
        'file_name': 'w.zip',
        'size': _size,
        'received': received,
        'part_max_bytes': 40,
        'read': null,
        'preview': null,
      },
    };

UploadSource _source() => UploadSource(
      open: () => Stream.value(_file),
      openAt: (from) => Stream.value(_file.sublist(from)),
    );

/// Keeps what arrives, as the server does.
class _Server {
  final List<int> held = [];

  /// Answers part number n by itself when not null.
  http.Response? Function(int part, http.Request request)? instead;
  String state = 'waiting';
  int parts = 0;

  Future<http.Response> answer(http.Request request) async {
    if (request.method == 'GET') {
      return http.Response(
        jsonEncode({
          'names_shown': true,
          'import': _import(held.length, state: state),
        }),
        200,
      );
    }
    expect((request.method, request.url.path), ('PUT', '/slack-import/file'));
    final part = parts++;
    if (instead?.call(part, request) case final answer?) return answer;
    expect(request.url.queryParameters['offset'], '${held.length}');
    held.addAll(request.bodyBytes);
    return http.Response(jsonEncode(_import(held.length)), 200);
  }
}

Future<void> _send(
  _Server server, {
  int received = 0,
  void Function(bool)? onRetrying,
  UploadCancelToken? cancel,
}) =>
    testApi(server.answer).sendSlackExport(
      DiscordImport.fromJson(_import(received)),
      _source(),
      onRetrying: onRetrying,
      cancel: cancel,
      backoff: (_) => Duration.zero,
    );

void main() {
  test('beginning names the file and its size', () async {
    final api = testApi((request) async {
      expect((request.method, request.url.path), ('POST', '/slack-import'));
      expect(jsonDecode(request.body), {'file_name': 'w.zip', 'size': _size});
      return http.Response(jsonEncode(_import(0)), 201);
    });
    final begun = await api.beginSlackImport(fileName: 'w.zip', size: _size);
    expect(begun.origin, ImportOrigin.slack);
    expect((begun.export!.fileName, begun.export!.isWhole), ('w.zip', false));
  });

  test('a copy that names no origin came from Discord', () {
    final json = _import(0)..remove('origin');
    expect(DiscordImport.fromJson(json).origin, ImportOrigin.discord);
  });

  test('the file arrives whole, in parts no larger than allowed', () async {
    final server = _Server();
    await _send(server);
    expect(server.held, _file);
    expect(server.parts, greaterThanOrEqualTo(3));
  });

  test('a lost connection goes on from what the server holds', () async {
    final server = _Server();
    // The part arrived, and only its answer was lost.
    server.instead = (part, request) {
      if (part != 1) return null;
      server.held.addAll(request.bodyBytes);
      throw http.ClientException('connection lost');
    };
    final said = <bool>[];
    await _send(server, onRetrying: said.add);
    expect(server.held, _file);
    expect(said, [true, false]);
  });

  test('what is there already is not sent again', () async {
    final server = _Server()..held.addAll(_file.sublist(0, 60));
    await _send(server, received: 60);
    expect(server.held, _file);
  });

  test('a refusal ends it', () async {
    final server = _Server()
      ..instead = (_, __) => http.Response('{"error":"too large"}', 413);
    await expectLater(_send(server), throwsA(isA<ApiException>()));
    expect(server.parts, 1);
  });

  test('a copy that was cancelled elsewhere ends it', () async {
    final server = _Server()..state = 'cancelled';
    server.instead = (_, __) => throw http.ClientException('connection lost');
    await _send(server);
    expect(server.parts, 1);
  });

  test('cancelling stops the waiting', () async {
    final cancel = UploadCancelToken();
    final server = _Server()
      ..instead = (_, __) => throw http.ClientException('connection lost');
    final sending = _send(
      server,
      cancel: cancel,
      onRetrying: (_) => cancel.cancel(),
    );
    await expectLater(sending, throwsA(isA<UploadCancelled>()));
  });
}
