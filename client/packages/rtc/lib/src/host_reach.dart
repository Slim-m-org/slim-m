// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Whether a call's host answers a TCP connect; never on the web, which has no sockets.
library;

export 'host_reach_web.dart' if (dart.library.io) 'host_reach_io.dart';
