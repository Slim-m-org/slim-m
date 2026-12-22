// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The non-browser half of `browser_forward_step.dart`.
library;

/// There is no history to step outside a browser, so it reports that nothing moved.
Future<bool> stepBrowserForward() async => false;
