// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Bounds the request LiveKit makes after a failed signalling dial.
library;

export 'signal_check_limit_web.dart'
    if (dart.library.io) 'signal_check_limit_io.dart';
