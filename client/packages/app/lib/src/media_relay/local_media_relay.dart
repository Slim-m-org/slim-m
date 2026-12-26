// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Feeds a native player from the app's own HTTP client.
///
/// The player reads from an address on this device and never learns the real
/// one or any credential; every read goes out through the app's connection,
/// with the same certificate checks, routes and token refresh as any other
/// request. See docs/dependencies.md, the `media_kit` entry.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart' show AppLifecycleListener;
import 'package:slimm_api/api.dart' as api;

import 'relay_address.dart';

/// Asks the real source for a `Range` header value, or the whole file on null.
typedef RelayFetch = Future<api.AttachmentDownload> Function(String? range);

/// What a player asks for first, fetched before it is even told the address.
const _wholeFile = 'bytes=0-';

class LocalMediaRelay {
  LocalMediaRelay._(this._server, this._fetch, this._first)
    : _port = _server.port,
      _path = '/${_secret()}' {
    _listen(_server);
    // iOS may take a listening socket away while the app is suspended.
    if (defaultTargetPlatform == TargetPlatform.iOS) {
      _lifecycle = AppLifecycleListener(onResume: () => unawaited(revive()));
    }
  }

  /// Opens the source and starts serving it; a source that cannot be opened
  /// throws here, before a player is involved.
  static Future<LocalMediaRelay> open(RelayFetch fetch) async {
    final first = await fetch(_wholeFile);
    try {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      return LocalMediaRelay._(server, fetch, first);
    } on Object {
      _discard(first);
      rethrow;
    }
  }

  HttpServer _server;
  final RelayFetch _fetch;
  final int _port;
  final String _path;
  api.AttachmentDownload? _first;
  AppLifecycleListener? _lifecycle;
  bool _closed = false;

  /// What a `Media` for `createRelayPlayer` carries; see `relay_address.dart`.
  late final String playerUri = nameRelayAddress(uri.toString());

  /// The address that is read; whoever does not know it gets a 404.
  Uri get uri => Uri(
    scheme: 'http',
    host: InternetAddress.loopbackIPv4.address,
    port: _port,
    path: _path,
  );

  static String _secret() {
    final random = Random.secure();
    return base64Url
        .encode([for (var i = 0; i < 32; i++) random.nextInt(256)])
        .replaceAll('=', '');
  }

  void _listen(HttpServer server) => server.listen(
    (request) => unawaited(_serve(request)),
    onError: (Object error, StackTrace stack) => api.AppLog.swallowed(
      api.LogTag.media,
      'The local media address dropped a connection',
      error,
      stack,
    ),
  );

  Future<void> _serve(HttpRequest request) async {
    final response = request.response;
    if (_closed || request.method != 'GET' || request.uri.path != _path) {
      return _refuse(response, HttpStatus.notFound);
    }
    final api.AttachmentDownload media;
    try {
      media = await _read(request.headers.value(HttpHeaders.rangeHeader));
    } on Object catch (error, stack) {
      api.reportFailure(api.LogTag.media, 'read the media', error, stack);
      return _refuse(response, HttpStatus.badGateway);
    }
    if (_closed) return _discard(media);
    try {
      response.statusCode = media.statusCode;
      response
        ..contentLength = media.contentLength ?? -1
        ..bufferOutput = false;
      final headers = response.headers
        ..set(HttpHeaders.contentTypeHeader, media.contentType);
      if (media.contentRange case final range?) {
        headers.set(HttpHeaders.contentRangeHeader, range);
      }
      if (media.acceptRanges case final ranges?) {
        headers.set(HttpHeaders.acceptRangesHeader, ranges);
      }
      await response.addStream(media.body);
      await response.close();
    } on Object catch (error, stack) {
      // A player drops its connection on every seek, so this is routine.
      api.AppLog.swallowed(
        api.LogTag.media,
        'A media read ended early',
        error,
        stack,
      );
    }
  }

  Future<api.AttachmentDownload> _read(String? range) async {
    final first = _first;
    if (range == _wholeFile && first != null) {
      _first = null;
      return first;
    }
    return _fetch(range);
  }

  static Future<void> _refuse(HttpResponse response, int status) async {
    response.statusCode = status;
    try {
      await response.close();
    } on Object catch (error, stack) {
      api.AppLog.swallowed(
        api.LogTag.media,
        'A refused media read was already gone',
        error,
        stack,
      );
    }
  }

  static void _discard(api.AttachmentDownload media) =>
      unawaited(media.body.listen(null, onError: (_) {}).cancel());

  /// Listens again on the same port if the address stopped answering.
  @visibleForTesting
  Future<void> revive() async {
    try {
      final probe = await Socket.connect(
        InternetAddress.loopbackIPv4,
        _port,
        timeout: const Duration(seconds: 1),
      );
      probe.destroy();
      return;
    } on Object catch (error, stack) {
      api.AppLog.swallowed(
        api.LogTag.media,
        'The local media address is gone; opening it again',
        error,
        stack,
      );
    }
    if (_closed) return;
    try {
      await _server.close(force: true);
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, _port);
      if (_closed) return unawaited(server.close(force: true));
      _listen(_server = server);
    } on Object catch (error, stack) {
      api.reportFailure(api.LogTag.media, 'reopen the media', error, stack);
    }
  }

  /// Stops serving and drops every open read.
  void close() {
    if (_closed) return;
    _closed = true;
    forgetRelayAddress(playerUri);
    _lifecycle?.dispose();
    if (_first case final unread?) _discard(unread);
    _first = null;
    unawaited(_server.close(force: true));
  }

  @visibleForTesting
  Future<void> debugLoseListener() => _server.close(force: true);
}
