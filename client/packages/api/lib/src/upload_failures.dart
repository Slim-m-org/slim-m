// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Which upload failures a retry can fix, and which a session can.
library;

import 'exceptions.dart';

/// The status the server answers when a body stopped before its declared
/// length; a resumable part kept the bytes that arrived.
const kUploadCutStatus = 408;

/// What Traefik answers when its own read timeout gave up on a slow body,
/// measured with a 10 s `readTimeout`: to it the client closed the request.
const _proxyGaveUpReading = 499;

bool _cut(int statusCode) =>
    statusCode == kUploadCutStatus || statusCode == _proxyGaveUpReading;

enum UploadFailure { transient, gone, fatal }

UploadFailure classifyUploadFailure(ApiException e) => switch (e) {
      // A proxy answers 404 while the server behind it restarts.
      NotFoundException(:final unexplained) =>
        unexplained ? UploadFailure.transient : UploadFailure.gone,
      TransportException() ||
      ConflictException() ||
      RateLimitedException() ||
      UnavailableException() =>
        UploadFailure.transient,
      ServerException(:final statusCode) =>
        _cut(statusCode) || (statusCode >= 500 && statusCode != 507)
            ? UploadFailure.transient
            : UploadFailure.fatal,
      _ => UploadFailure.fatal,
    };

/// A gateway answer or a cut body, which is how a proxy or the server reports
/// that a body arrived too slowly; the next part is sent smaller.
bool proxyCut(ApiException e) =>
    e is ServerException &&
    (e.statusCode == 502 || e.statusCode == 504 || _cut(e.statusCode));

/// Whether a single request that failed with [e] might get through as a
/// resumable session: a dropped or cut body, or a server that was briefly
/// away. Not a rate limit, which a session's create would meet again.
bool sessionMightRecover(ApiException e) =>
    classifyUploadFailure(e) == UploadFailure.transient &&
    e is! RateLimitedException;
