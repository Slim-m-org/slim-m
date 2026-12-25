// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Whether this Linux session shares through xdg-desktop-portal; false on web.
library;

export 'share_portal_web.dart' if (dart.library.io) 'share_portal_io.dart';
