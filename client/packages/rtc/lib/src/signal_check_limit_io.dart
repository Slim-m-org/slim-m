// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Bounds the request LiveKit makes after a failed signalling dial.
library;

import 'dart:io';

/// Runs [body] so that the HTTP clients it makes give a connect up after [limit].
T withConnectLimit<T>(Duration limit, T Function() body) =>
    HttpOverrides.runWithHttpOverrides(
      body,
      _ConnectLimit(HttpOverrides.current, limit),
    );

class _ConnectLimit extends HttpOverrides {
  _ConnectLimit(this._outer, this._limit);

  final HttpOverrides? _outer;
  final Duration _limit;

  @override
  HttpClient createHttpClient(SecurityContext? context) =>
      (_outer?.createHttpClient(context) ?? super.createHttpClient(context))
        ..connectionTimeout = _limit;
}
