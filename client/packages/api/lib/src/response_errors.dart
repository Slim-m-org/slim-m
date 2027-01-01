// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What a refused request means: the status and the error body, read into the
/// [ApiException] a caller catches.
library;

import 'dart:convert';

import 'package:http/http.dart' as http;

import 'client.dart';
import 'exceptions.dart';
import 'logging/app_log.dart';

extension SlimmApiErrors on SlimmApi {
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
      // Without a code it is a body the server could not read, which is no answer to a person.
      422 when code != null => BadRequestException(reason, code: code),
      _ => ServerException(reason, response.statusCode),
    };
  }
}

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
