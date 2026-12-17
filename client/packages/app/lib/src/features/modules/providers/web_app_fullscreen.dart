// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Full screen for a web app's page: the whole window on desktop, the browser
/// tab on the web. Other platforms resolve to a stub that does nothing.
library;

export 'web_app_fullscreen_stub.dart'
    if (dart.library.js_interop) 'web_app_fullscreen_web.dart';
