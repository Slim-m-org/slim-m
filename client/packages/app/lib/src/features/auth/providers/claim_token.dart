// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The owner's `?claim=` link (`SLIMM_CLAIM_TOKEN`): read once, then taken out of the address bar and history.
///
/// It is held in memory only, sent with the first registration on the page's own server, and never logged.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';

final claimTokenProvider = StateProvider<String?>((ref) => null);

/// The token in [page], or null; [rewrite] gets the address without it, so it does not stay on screen.
String? takeClaimToken(Uri? page, void Function(Uri address) rewrite) {
  final token = page?.queryParameters['claim'];
  if (page == null || token == null) return null;
  final rest = Map<String, List<String>>.of(page.queryParametersAll)
    ..remove('claim');
  rewrite(
    Uri(
      scheme: page.scheme,
      userInfo: page.userInfo,
      host: page.host,
      port: page.hasPort ? page.port : null,
      path: page.path,
      queryParameters: rest.isEmpty ? null : rest,
      fragment: page.hasFragment ? page.fragment : null,
    ),
  );
  return token.isEmpty ? null : token;
}
