// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What was picked in a browser's own chooser; null outside a browser.
library;

export 'browser_share_surface_io.dart'
    if (dart.library.js_interop) 'browser_share_surface_web.dart';
