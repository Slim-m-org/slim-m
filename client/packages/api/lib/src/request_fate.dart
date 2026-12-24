// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What a request that got no usable answer can be said to have done.
library;

import 'connect_failure_web.dart'
    if (dart.library.io) 'connect_failure_io.dart';
import 'exceptions.dart';

const _reads = {'GET', 'HEAD'};

/// The fate of a [method] request that failed, from what stopped it when that is known.
RequestFate fateOf(String method, [Object? cause]) {
  if (_reads.contains(method)) return RequestFate.readOnly;
  return cause != null && neverConnected(cause)
      ? RequestFate.neverSent
      : RequestFate.maybeApplied;
}
