// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The non-web half of `web_page.dart`: there is no page to reload or poll.
library;

Future<String?> fetchLiveWebBuild() async => null;

void reloadPage() {}

void reloadOnAddress(bool Function(Uri address) wanted) {}

void rewriteAddress(Uri address) {}
