// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The non-web half of `browser_reach.dart`: no browser blocks anything here.
library;

Future<bool?> answersOutsideBrowserRules(Uri server) async => null;

bool browserSaysOnline() => true;

Stream<void> browserCameOnline() => const Stream.empty();
