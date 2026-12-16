// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The web build's page for a module's web app: a sandboxed iframe. Other
/// platforms resolve to a stub that is never built.
library;

export 'web_app_frame_stub.dart'
    if (dart.library.js_interop) 'web_app_frame_web.dart';
