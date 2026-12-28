// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Dials the call's signalling socket so that giving up on it really ends it; the browser offers no such dial.
library;

export 'signal_dial_web.dart' if (dart.library.io) 'signal_dial_io.dart';
