// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
library;

import 'action_name.dart';
import 'logging/log_scrub.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';
import 'package:http/http.dart' as http;
import 'connection_test.dart';
import 'exceptions.dart';
import 'request_fate.dart';
import 'upload_source.dart';
import 'client.dart';
import 'client_transport.dart';
import 'web_session_flow.dart';

const _diagnosticsChunk = 64 * 1024;
const _diagnosticsDeadline = Duration(minutes: 2);
const _cloudflareRayHeader = 'cf-ray';

/// The connection test's view of this server: the routes a device can take.
extension SlimmApiDiagnostics on SlimmApi {
  /// One probe per route to measure: the server's own network when it
  /// advertised an address, and the internet. Each owns a connection the
  /// caller closes through [ConnectionProbe.close]. A transfer that moves
  /// nothing for [stall] fails with a [TransportException].
  List<(ConnectionRoute, ConnectionProbe)> connectionProbes({
    Duration stall = _diagnosticsDeadline,
  }) {
    final route = link.route;
    final lan = route?.pinnedClient(direct: true);
    final internet = route?.pinnedClient(direct: false);
    return [
      if (lan != null)
        (ConnectionRoute.lan, _ApiProbe(this, lan, stall: stall)),
      (
        lan == null && isLocalHost(baseUrl.host)
            ? ConnectionRoute.lan
            : ConnectionRoute.internet,
        _ApiProbe(
          this,
          internet ?? link.client,
          owns: internet != null,
          stall: stall,
        ),
      ),
    ];
  }
}

/// [body] cut short with [UploadCancelled] when [cancel] trips, chunk or no chunk.
Stream<List<int>> _stopOnCancel(
  Stream<List<int>> body,
  UploadCancelToken? cancel,
) async* {
  if (cancel == null) {
    yield* body;
    return;
  }
  final cancelled = cancel.whenCancelled.then<bool?>((_) => null);
  final iterator = StreamIterator(body);
  try {
    while (true) {
      final more = await Future.any<bool?>([iterator.moveNext(), cancelled]);
      if (more == null) throw const UploadCancelled();
      if (!more) return;
      yield iterator.current;
    }
  } finally {
    unawaited(iterator.cancel());
  }
}

class _ApiProbe implements ConnectionProbe {
  _ApiProbe(this._api, this._client, {this.owns = true, required this.stall});

  final SlimmApi _api;
  final http.Client _client;
  final bool owns;
  final Duration stall;

  @override
  bool viaCloudflare = false;

  final Uint8List _block = _filler();

  static Uint8List _filler() {
    final random = math.Random(7);
    return Uint8List.fromList(
      List<int>.generate(_diagnosticsChunk, (_) => random.nextInt(256)),
    );
  }

  @override
  Future<Duration> ping({UploadCancelToken? cancel}) async {
    cancel?.throwIfCancelled();
    final clock = Stopwatch()..start();
    await _api.send(
      'GET',
      '/diagnostics/ping',
      over: _client,
      onHeaders: (headers) {
        if (headers.containsKey(_cloudflareRayHeader)) viaCloudflare = true;
      },
    );
    return clock.elapsed;
  }

  @override
  Future<ProbeTransfer> download(
    int bytes, {
    UploadCancelToken? cancel,
    void Function(int done)? onProgress,
  }) async {
    final request = await _api._diagnosticsRequest(
      'GET',
      '/diagnostics/download',
      query: {'bytes': '$bytes'},
    );
    final asked = Stopwatch()..start();
    final response = await _api._diagnosticsSend(_client, request);
    if (response.headers.containsKey(_cloudflareRayHeader)) {
      viaCloudflare = true;
    }
    if (response.statusCode != 200) {
      throw _api.errorFor(await http.Response.fromStream(response));
    }
    final clock = Stopwatch();
    var timed = 0;
    var received = 0;
    try {
      await for (final chunk in _stopOnCancel(
        response.stream.timeout(stall),
        cancel,
      )) {
        cancel?.throwIfCancelled();
        received += chunk.length;
        // The first chunk starts the clock uncounted: what the socket buffered before it was never timed.
        if (!clock.isRunning) {
          clock.start();
        } else {
          timed += chunk.length;
        }
        onProgress?.call(received);
      }
    } on UploadCancelled {
      rethrow;
    } catch (e) {
      throw TransportException(
          requestFailure('GET', '/diagnostics/download', e),
          fate: RequestFate.readOnly);
    }
    // A one-chunk body has nothing inside to time, so the whole request is the honest figure.
    if (timed == 0) return ProbeTransfer(received, asked.elapsed);
    return ProbeTransfer(timed, clock.elapsed);
  }

  @override
  Future<ProbeTransfer> upload(
    int bytes, {
    UploadCancelToken? cancel,
    void Function(int done)? onProgress,
  }) async {
    final request = await _api._diagnosticsRequest(
        'POST', '/diagnostics/upload') as http.StreamedRequest;
    request.contentLength = bytes;
    final clock = Stopwatch()..start();
    unawaited(
      request.sink
          .addStream(_body(bytes, cancel, onProgress))
          .then((_) => request.sink.close())
          .catchError((Object e, StackTrace st) {
        request.sink.addError(e, st);
        request.sink.close();
      }),
    );
    final response = await _api._diagnosticsSend(_client, request);
    if (response.headers.containsKey(_cloudflareRayHeader)) {
      viaCloudflare = true;
    }
    final http.Response full;
    try {
      full = await http.Response.fromStream(response).timeout(stall);
    } on TimeoutException {
      throw const TransportException('POST /diagnostics/upload got no answer');
    }
    if (full.statusCode != 200) throw _api.errorFor(full);
    return _uploadTiming(full, bytes, clock.elapsed);
  }

  /// The server's own receipt timing, which leaves out the client's buffering.
  /// A proxy that buffers the whole request (Cloudflare) makes that look
  /// instant, so there the sender's end-to-end time is the honest one.
  ProbeTransfer _uploadTiming(http.Response full, int bytes, Duration sent) {
    final whole = ProbeTransfer(bytes, sent);
    if (viaCloudflare) return whole;
    try {
      final body = jsonDecode(full.body);
      if (body is! Map) return whole;
      final timedBytes = body['timed_bytes'];
      final micros = body['duration_us'];
      if (timedBytes is! int || micros is! int || timedBytes <= 0) return whole;
      return ProbeTransfer(timedBytes, Duration(microseconds: micros));
    } on FormatException {
      return whole;
    }
  }

  Stream<List<int>> _body(
    int bytes,
    UploadCancelToken? cancel,
    void Function(int done)? onProgress,
  ) async* {
    var sent = 0;
    while (sent < bytes) {
      cancel?.throwIfCancelled();
      final take = math.min(_block.length, bytes - sent);
      sent += take;
      onProgress?.call(sent);
      yield Uint8List.sublistView(_block, 0, take);
    }
  }

  @override
  void close() {
    if (owns) _client.close();
  }
}

extension on SlimmApi {
  Future<http.BaseRequest> _diagnosticsRequest(
    String method,
    String path, {
    Map<String, String>? query,
  }) async {
    await awaitTrust();
    final refreshing = ensureAccessToken();
    if (refreshing != null) await refreshing;
    final token = session.tokens?.accessToken;
    if (token == null) throw const UnauthorizedException('not signed in');
    final uri = requestUri(path, query);
    final request = method == 'POST'
        ? http.StreamedRequest(method, uri)
        : http.Request(method, uri);
    request.headers['authorization'] = 'Bearer $token';
    if (method == 'POST') {
      request.headers['content-type'] = 'application/octet-stream';
    }
    return request;
  }

  Future<http.StreamedResponse> _diagnosticsSend(
    http.Client client,
    http.BaseRequest request,
  ) async {
    try {
      return await client.send(request).timeout(_diagnosticsDeadline);
    } on TimeoutException {
      throw TransportException(
          '${request.method} ${reducedPath(request.url.path)} got no answer',
          fate: fateOf(request.method));
    } catch (e) {
      throw TransportException(
          requestFailure(request.method, request.url.path, e),
          fate: fateOf(request.method, e));
    }
  }
}
