// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A browser page served by a slim-m server itself belongs to that Space: it opens its sign-in, not the three ways in.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart';

import '../../../providers/providers.dart';
import '../../../providers/web_session.dart';
import '../../../server_address_reduction.dart';
import '../../../server_scheme_policy.dart';
import 'first_contact.dart';
import 'server_identity_proof.dart';

/// Whether [server] is the address the page at [page] was loaded from.
bool isPageServer(Uri server, Uri? page) =>
    page != null &&
    server.scheme == page.scheme &&
    server.host == page.host &&
    server.port == page.port;

/// Points the app at the page's own origin when nothing is chosen yet and a slim-m server answers there.
///
/// The choice is not saved: signing in saves it, and until then the next visit asks again.
Future<void> adoptPageServer(
  ProviderContainer container, {
  Duration timeout = const Duration(seconds: 5),
}) async {
  final page = container.read(webPageProvider);
  if (page == null || container.read(chosenServerProvider) != null) return;
  if (!page.isScheme('http') && !page.isScheme('https')) return;
  final origin = reduceServerAddress(page);
  if (requireSecureScheme(origin) != null) return;
  final client = container.read(probeApiProvider)(origin);
  try {
    final version = await client.version().timeout(timeout);
    if (version.name != 'slim-m') return;
    await _noteFirstContact(container, origin);
    if (container.read(chosenServerProvider) != null) return;
    container.read(chosenServerProvider.notifier).restore(origin);
  } catch (error, stack) {
    AppLog.swallowed(
      LogTag.auth,
      'No Space answers at this page\'s own address',
      error,
      stack,
    );
  } finally {
    client.close();
  }
}

/// So the form offers a Space never met here as new, not as "Welcome back".
Future<void> _noteFirstContact(ProviderContainer container, Uri origin) async {
  final handle = identityHandleFor(origin);
  try {
    if (await container.read(keyStoreProvider).read(handle) != null) return;
  } catch (error, stack) {
    AppLog.swallowed(LogTag.auth, 'Could not read a pinned key', error, stack);
  }
  container
      .read(firstContactServersProvider.notifier)
      .update((handles) => {...handles, handle});
}
