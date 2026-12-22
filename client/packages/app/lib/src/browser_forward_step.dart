// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Steps the browser history forward one entry, so a back the app swallowed leaves no new entry.
library;

export 'browser_forward_step_stub.dart'
    if (dart.library.js_interop) 'browser_forward_step_web.dart';
