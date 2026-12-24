// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The owner's `?claim=` link (`SLIMM_CLAIM_TOKEN`): read once, then taken out of the address bar and history.
///
/// It is held in memory only, sent with the first registration on the page's own server, and never logged.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';

final claimTokenProvider = StateProvider<String?>((ref) => null);

/// The token in [page], or null; [rewrite] gets the address without it, so it does not stay on screen.
///
/// Works on the raw query, because decoding all of it throws on an escape that is not UTF-8 and nothing would start.
String? takeClaimToken(Uri? page, void Function(Uri address) rewrite) {
  if (page == null) return null;
  bool isClaim(String part) => part.split('=').first == 'claim';
  final parts = page.query.split('&');
  final claims = parts.where(isClaim);
  if (claims.isEmpty) return null;
  final rest = parts.where((part) => !isClaim(part)).join('&');
  rewrite(
    Uri(
      scheme: page.scheme,
      userInfo: page.userInfo,
      host: page.host,
      port: page.hasPort ? page.port : null,
      path: page.path,
      query: rest.isEmpty ? null : rest,
      fragment: page.hasFragment ? page.fragment : null,
    ),
  );
  return _decoded(claims.last.split('=').skip(1).join('='));
}

String? _decoded(String raw) {
  try {
    final token = Uri.decodeQueryComponent(raw);
    return token.isEmpty ? null : token;
  } on FormatException {
    return null;
  }
}
