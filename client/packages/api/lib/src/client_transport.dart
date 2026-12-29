// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
library;

import 'logging/log_scrub.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';
import 'package:http/http.dart' as http;
import 'bounded_reply.dart';
import 'exceptions.dart';
import 'logging/app_log.dart';
import 'models.dart';
import 'rate_limit_wait.dart';
import 'request_fate.dart';
import 'action_name.dart';
import 'client.dart';
import 'web_session_flow.dart';

const _contentTypeHeader = 'content-type';

/// The only code in this package that speaks HTTP.
///
/// Every typed method in every other part of [SlimmApi] is a wrapper over
/// [send] or [fetchBytes], which is why the one-shot
/// refresh-and-replay, the status-to-exception mapping, and turning a path
/// built from a wire-supplied value into a safe request [Uri] are all
/// written once, here, rather than per endpoint.
/// How long an ordinary request may take before the caller stops waiting.
///
/// Above the server's own 30-second request timeout on purpose, so a server
/// that is going to answer gets to, and this only fires when nothing is coming
/// back at all. Without it there is no deadline anywhere: `http.Client` sets
/// none on either backend, so a server that accepts a connection and never
/// answers hangs its caller for the life of the process. The reachable case is
/// a mobile network transition, and the visible one is a spinner whose
/// `finally` never runs.
const requestDeadline = Duration(seconds: 45);

/// The same, for a request whose body is the point: an upload, or an
/// attachment or avatar fetch.
///
/// Longer because ten megabytes over a poor link legitimately takes minutes,
/// and a deadline that kills a transfer which is making progress is worse than
/// the hang it replaces.
const transferDeadline = Duration(minutes: 3);

/// How long a finished upload may wait for the server to answer.
///
/// The server may decode, re-encode and recompress an image, or hash the whole
/// file, before it replies, so this outlasts [transferDeadline].
const uploadAnswerDeadline = Duration(minutes: 10);

/// Methods a repeat cannot double up: a POST might already have landed.
const _replayable = {'GET', 'HEAD', 'PUT', 'DELETE'};

extension SlimmApiTransport on SlimmApi {
  Future<Object?> send(
    String method,
    String path, {
    Map<String, dynamic>? body,
    List<int>? bytes,
    Map<String, String>? query,
    bool authenticated = true,
    bool expectNoContent = false,
    bool isRetry = false,
    // How often this read was already refused for asking too often.
    int refusals = 0,
    void Function(int status)? onStatus,
    http.Client? over,
    void Function(Map<String, String> headers)? onHeaders,
    // One attempt only, never replayed or refreshed: a request timed as a sample of the path.
    bool once = false,
    // For a JSON call whose body or work is large; defaults to the request or transfer deadline.
    Duration? deadline,
    // Completing this cancels the request, so a late reply cannot touch the browser's cookie.
    Future<void>? abort,
  }) async {
    // Inline, not awaitTrust: a trusted server must not cost every request a turn.
    if (authenticated) {
      final hold = trustGate?.call();
      if (hold != null) await hold;
    }
    if (authenticated && !once) {
      final refreshing = ensureAccessToken();
      if (refreshing != null) await _rotatingBefore(method, refreshing);
    }
    final sentWith = session.tokens?.accessToken;
    final signIn = session.signIns;
    final sentBy = session.tokens?.userId;
    Future<http.Response> attempt() => _perform(
          _buildRequest(
            method,
            requestUri(path, query),
            body: body,
            bytes: bytes,
            authenticated: authenticated,
            abort: abort,
          ),
          '$method $path',
          deadline:
              deadline ?? (bytes == null ? requestDeadline : transferDeadline),
          over: over,
          maxBytes: unvouched ? unvouchedReplyBytes : null,
        );

    // Set when an attempt that got no answer may have been carried out all the same.
    TransportException? applied;
    final http.Response response;
    try {
      response = once
          ? await attempt()
          : await replayingDroppedSocket(method, attempt, onDropped: (dropped) {
              if (dropped.fate == RequestFate.maybeApplied) applied = dropped;
            });
    } on TransportException {
      if (actionName(method, path) case final action?) {
        onAction?.call(action, null);
      }
      rethrow;
    }
    onHeaders?.call(response.headers);
    if (actionName(method, path) case final action?) {
      onAction?.call(action, response.statusCode);
    }

    Future<Object?> again({required bool isRetry, required int refusals}) =>
        send(
          method,
          path,
          body: body,
          bytes: bytes,
          query: query,
          authenticated: authenticated,
          expectNoContent: expectNoContent,
          onStatus: onStatus,
          over: over,
          onHeaders: onHeaders,
          deadline: deadline,
          abort: abort,
          isRetry: isRetry,
          refusals: refusals,
        );

    // One automatic rotation, then replay. Only for authenticated calls, and
    // never twice for the same request.
    if (response.statusCode == 401 &&
        authenticated &&
        !isRetry &&
        !once &&
        session.tokens != null) {
      try {
        await _rotatingBefore(
            method, refreshUnlessRotated(sentWith, sentBy: sentBy));
        // The same person signing in again keeps the id but is not who sent this.
        if (session.signIns != signIn) {
          throw const UnauthorizedException('signed in again since');
        }
        return await again(isRetry: true, refusals: refusals);
      } on TransportException catch (e) {
        // What the replay could not send says nothing about the attempt before it.
        final earlier = applied;
        if (earlier != null && e.fate == RequestFate.neverSent) throw earlier;
        rethrow;
      }
    }

    // Sign-in is the one call with two *successful* outcomes; see `SlimmApiAuth.login`.
    onStatus?.call(response.statusCode);
    if (_isSuccess(response, expectNoContent)) {
      if (response.statusCode == 204 || expectNoContent) return null;
      return decodeJsonReply(response, method, path);
    }
    final error = errorFor(response);
    // Only a read: a write says itself when it may be repeated.
    if (error is RateLimitedException &&
        method == 'GET' &&
        authenticated &&
        !once) {
      final wait = waitOutRefusal(error, refusals);
      if (wait != null) {
        await Future<void>.delayed(wait);
        if (session.signIns != signIn || !session.isSignedIn) throw error;
        return again(isRetry: isRetry, refusals: refusals + 1);
      }
      throw RateLimitedException(error.message,
          retryAfter: error.retryAfter, waitedOut: refusals > 0);
    }
    throw error;
  }

  /// Runs [attempt], and once more when it died on a dropped socket and [method] is safe to repeat.
  ///
  /// A phone back from the background finds its pooled sockets dead; a fresh one answers.
  Future<T> replayingDroppedSocket<T>(
    String method,
    Future<T> Function() attempt, {
    void Function(TransportException dropped)? onDropped,
  }) async {
    try {
      return await attempt();
    } on ConnectionDroppedException catch (first) {
      if (!_replayable.contains(method)) rethrow;
      onDropped?.call(first);
      try {
        return await attempt();
      } on TransportException catch (second) {
        // A retry that never connected says nothing about the attempt before it.
        if (first.fate == RequestFate.maybeApplied &&
            second.fate == RequestFate.neverSent) {
          throw first;
        }
        rethrow;
      }
    }
  }

  /// Waits for a token rotation a [method] request depends on; if that fails,
  /// the request itself was not sent, or was refused and so not carried out.
  Future<void> _rotatingBefore(String method, Future<void> rotation) async {
    try {
      await rotation;
    } on TransportException catch (e, stack) {
      final fate = fateOf(method) == RequestFate.readOnly
          ? RequestFate.readOnly
          : RequestFate.neverSent;
      Error.throwWithStackTrace(e.withFate(fate), stack);
    }
  }

  http.Request _buildRequest(
    String method,
    Uri uri, {
    Map<String, dynamic>? body,
    List<int>? bytes,
    required bool authenticated,
    Future<void>? abort,
  }) {
    final request = (abort == null
        ? http.Request(method, uri)
        : http.AbortableRequest(method, uri, abortTrigger: abort))
      ..followRedirects = !unvouched;
    if (webSession) nameCookieFlow(request);
    if (bytes != null) {
      // An upload (an attachment or an avatar): the request body is the raw
      // bytes, never JSON, though the response below still is.
      request.headers[_contentTypeHeader] = 'application/octet-stream';
      request.bodyBytes = bytes;
    } else if (body != null) {
      request.headers[_contentTypeHeader] = 'application/json';
      request.body = jsonEncode(body);
    }
    if (authenticated) {
      final token = session.tokens?.accessToken;
      if (token == null) {
        throw const UnauthorizedException('not signed in');
      }
      request.headers['authorization'] = 'Bearer $token';
    }
    return request;
  }

  bool _isSuccess(http.Response response, bool expectNoContent) {
    final status = response.statusCode;
    return status == 204 ||
        (expectNoContent && status < 300) ||
        (status >= 200 && status < 300);
  }

  /// The JSON in a success reply to [method] [path], or an [UnreadableReplyException] when it is not JSON.
  ///
  /// For the calls that read a response themselves instead of going through [send].
  Object? decodeJsonReply(http.Response response, String method, String path) {
    if (response.body.isEmpty) return null;
    try {
      return jsonDecode(response.body) as Object;
    } catch (e) {
      throw UnreadableReplyException(
          'could not decode the reply to $method ${reducedPath(path)}: '
          '${wordError(e)}',
          fate: fateOf(method));
    }
  }

  /// Like [send], for an authenticated GET whose response is raw bytes
  /// rather than JSON (an attachment or an avatar fetch): the same one-shot
  /// refresh-and-retry and error mapping, without a JSON decode that would
  /// only fail on a body that was never JSON to begin with.
  Future<FetchedBytes> fetchBytes(
    String path, {
    Map<String, String>? query,
    bool isRetry = false,
  }) async {
    final hold = trustGate?.call();
    if (hold != null) await hold;
    final refreshing = ensureAccessToken();
    if (refreshing != null) await refreshing;
    final token = session.tokens?.accessToken;
    final sentBy = session.tokens?.userId;
    if (token == null) {
      throw const UnauthorizedException('not signed in');
    }
    final uri = requestUri(path, query);
    final response = await replayingDroppedSocket('GET', () {
      final abort = Completer<void>();
      return _perform(
        http.AbortableRequest('GET', uri, abortTrigger: abort.future)
          ..headers['authorization'] = 'Bearer $token',
        'GET $path',
        deadline: transferDeadline,
        abort: abort,
      );
    });

    if (response.statusCode == 401 && !isRetry && session.tokens != null) {
      await refreshUnlessRotated(token, sentBy: sentBy);
      return fetchBytes(path, query: query, isRetry: true);
    }

    if (response.statusCode >= 200 && response.statusCode < 300) {
      return FetchedBytes(
        bytes: response.bodyBytes,
        contentType:
            response.headers[_contentTypeHeader] ?? 'application/octet-stream',
      );
    }
    throw errorFor(response);
  }

  /// An unauthenticated GET of raw bytes, such as an invite's icon, refused
  /// once the reply passes [maxBytes] and never following a redirect when
  /// [SlimmApi.unvouched].
  Future<Uint8List> fetchPublicBytes(String path,
      {required int maxBytes}) async {
    final uri = requestUri(path, null);
    final response = await replayingDroppedSocket('GET', () {
      final abort = Completer<void>();
      return _perform(
        http.AbortableRequest('GET', uri, abortTrigger: abort.future)
          ..followRedirects = !unvouched,
        'GET $path',
        deadline: requestDeadline,
        abort: abort,
        maxBytes: maxBytes,
      );
    });
    if (response.statusCode >= 200 && response.statusCode < 300) {
      return response.bodyBytes;
    }
    throw errorFor(response);
  }

  /// Sends [request] and reads its whole response under one [deadline],
  /// mapping every failure to a [TransportException] so a caller's existing
  /// `on ApiException` reaches it.
  ///
  /// The one place both entry points share, which is the point: a deadline
  /// added to [send] alone would have left the three byte-fetching routes
  /// unbounded with nothing failing to say so, and `fetchBytes` had been a
  /// hand-copy of this since it was written.
  ///
  /// The deadline covers the round trip rather than each half, so a slow
  /// response cannot be granted twice the budget by arriving in two stages.
  /// It is composed with `.then` and never by wrapping the send in
  /// `Future(() async { ... })`: that wrapper defers even *starting* the
  /// request by an event-loop turn, which is invisible against a real clock
  /// and moves every response a pump later under a widget test's fake one. It
  /// broke a dozen unrelated tests, only some of the time, and the failure
  /// names nothing relevant - the harness crashes with "Cannot add event while
  /// adding stream" and the job never finishes.
  /// What it does not do is cancel the request: `Future.timeout` abandons the
  /// wait, and the socket is left to the client's own cleanup. That is the
  /// difference between a caller that recovers and one that does not, which is
  /// what this is for.
  Future<http.Response> _perform(
    http.Request request,
    String label, {
    required Duration deadline,
    http.Client? over,
    Completer<void>? abort,
    int? maxBytes,
  }) async {
    final path = label.substring(label.indexOf(' ') + 1);
    try {
      // Chained, never `Future(() async { ... })`; see the note on this method.
      return await (over ?? link.client)
          .send(request)
          .then((streamed) => readBoundedReply(streamed, maxBytes))
          .timeout(deadline);
    } on UnreadableReplyException catch (e, stack) {
      if (abort != null && !abort.isCompleted) abort.complete();
      Error.throwWithStackTrace(e.withFate(fateOf(request.method)), stack);
    } on TimeoutException {
      // Closes the connection too, so the server stops sending a transfer nobody reads.
      if (abort != null && !abort.isCompleted) abort.complete();
      throw TransportException(
        '${request.method} ${reducedPath(path)} got no answer within ${deadline.inSeconds} seconds',
        fate: fateOf(request.method),
      );
    } on http.ClientException catch (e) {
      throw ConnectionDroppedException(requestFailure(request.method, path, e),
          fate: fateOf(request.method, e));
    } catch (e) {
      throw TransportException(requestFailure(request.method, path, e),
          fate: fateOf(request.method, e));
    }
  }

  /// Turns an already-interpolated [path] (e.g.
  /// `/messages/$messageId/reactions/$emoji`) into a request [Uri] without
  /// letting a wire-supplied value decide which resource it reaches.
  ///
  /// [Uri.replace]'s `path` parameter resolves `.`/`..` segments per RFC
  /// 3986, including a percent-encoded pair (`%2e%2e` reads the same as
  /// `..`), so a value this file did not choose - an emoji string, say -
  /// can walk the request off the endpoint that built it. Splitting on the
  /// literal `/` this file wrote and handing the pieces to `pathSegments`
  /// closes that for every segment: each piece is then one opaque value,
  /// so a `/` a caller wrote as `%2F` (see [Uri.encodeComponent]) stays inside
  /// its one segment, and a bare `%` or non-ASCII byte never adds a separator.
  /// `pathSegments` still resolves a piece that is *exactly* `.` or `..` the same way `path` does, so [_withoutDotSegment] escapes
  /// only those two literal values; every other segment renders exactly as
  /// `pathSegments` already renders it today.
  Uri requestUri(String path, Map<String, String>? query) {
    final parts = path.split('/');
    final segments =
        (parts.isNotEmpty && parts.first.isEmpty ? parts.skip(1) : parts)
            .map(_decodedSegment)
            .map(_withoutDotSegment)
            .toList(growable: false);
    return baseUrl.replace(pathSegments: segments, queryParameters: query);
  }

  ApiException errorFor(http.Response response) {
    var reason = 'request failed';
    var explained = false;
    int? missingPermissions;
    String? code;
    int? timedOutUntil;
    String? timeoutReason;
    ItemRefusal? item;
    var items = const <ItemRefusal>[];
    Duration? bodyRetryAfter;
    try {
      final decoded = jsonDecode(response.body);
      if (decoded is Map<String, dynamic> && decoded['error'] is String) {
        reason = decoded['error'] as String;
        explained = true;
      }
      if (decoded is Map<String, dynamic> &&
          decoded['missing_permissions'] is int) {
        missingPermissions = decoded['missing_permissions'] as int;
      }
      if (decoded is Map<String, dynamic> && decoded['code'] is String) {
        code = decoded['code'] as String;
      }
      if (decoded is Map<String, dynamic> &&
          decoded['timed_out_until'] is int) {
        timedOutUntil = decoded['timed_out_until'] as int;
        timeoutReason = decoded['timeout_reason'] as String?;
      }
      if (decoded is Map<String, dynamic> &&
          decoded['item_index'] is int &&
          (decoded['item_index'] as int) >= 0 &&
          decoded['item_code'] is String) {
        item = ItemRefusal(
          decoded['item_index'] as int,
          decoded['item_code'] as String,
          error: explained ? reason : null,
        );
        final listed = ItemRefusal.listFrom(decoded['items']);
        items = listed.isEmpty ? [item] : listed;
      }
      if (decoded is Map<String, dynamic> &&
          decoded['retry_after_seconds'] is int &&
          (decoded['retry_after_seconds'] as int) >= 0) {
        bodyRetryAfter = Duration(
          seconds: decoded['retry_after_seconds'] as int,
        );
      }
    } catch (error, stack) {
      AppLog.swallowed(
          LogTag.net,
          'The error response was not JSON; using the HTTP status instead',
          error,
          stack);
    }
    return switch (response.statusCode) {
      400 => BadRequestException(reason, item: item, items: items, code: code),
      401 => UnauthorizedException(reason, code: code),
      403 => ForbiddenException(
          reason,
          missingPermissions: missingPermissions,
          code: code,
          timedOutUntil: timedOutUntil,
          timeoutReason: timeoutReason,
          unexplained: !explained,
        ),
      404 => NotFoundException(reason, unexplained: !explained),
      409 => ConflictException(reason, item: item, items: items, code: code),
      429 => RateLimitedException(
          reason,
          retryAfter: _retryAfter(response) ?? bodyRetryAfter,
        ),
      501 => NotConfiguredException(reason),
      503 => UnavailableException(reason),
      _ => ServerException(reason, response.statusCode),
    };
  }
}

/// `.` and `..` are the only two path segments [Uri] resolves away per RFC
/// 3986, even when a segment arrives through `pathSegments` rather than a
/// raw `path` string; escaping just their dots leaves every other segment
/// exactly as `pathSegments` already renders it.
/// Reads the `%XX` escapes a caller wrote for a value holding a `/`, so
/// `pathSegments` renders them once instead of escaping the `%` again.
String _decodedSegment(String segment) {
  try {
    return Uri.decodeComponent(segment);
  } on FormatException {
    return segment;
  }
}

String _withoutDotSegment(String segment) => (segment == '.' || segment == '..')
    ? segment.replaceAll('.', '%2E')
    : segment;

/// The delay a `Retry-After` header names, or null if there is none or it
/// does not parse.
///
/// Only the delta-seconds form (RFC 9110 10.2.3) is read. A server older than
/// the rate-limit hint sends it on a slow-mode 429 only, so a caller with no
/// value here falls back to its own backoff.
/// The alternative HTTP-date form is deliberately not parsed: nothing this
/// server or a caller of it would ever send needs it.
Duration? _retryAfter(http.Response response) {
  final header = response.headers['retry-after'];
  if (header == null) return null;
  final seconds = int.tryParse(header.trim());
  if (seconds == null || seconds < 0) return null;
  return Duration(seconds: seconds);
}

/// [fromJson] over [json], or a [TransportException] when the reply is not the
/// object shape [what] promises, so no TypeError escapes the ApiException catches.
T decodeShape<T>(
  Object? json,
  String what,
  T Function(Map<String, dynamic>) fromJson,
) {
  try {
    return fromJson(json as Map<String, dynamic>);
  } on TypeError catch (e) {
    throw TransportException('unexpected reply to $what: $e');
  }
}
