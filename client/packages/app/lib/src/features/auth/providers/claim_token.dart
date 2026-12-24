// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The owner's `#claim=` link (`SLIMM_CLAIM_TOKEN`): read once, then taken out of the address bar and history.
///
/// A fragment never leaves the browser, so the token is in no proxy log and no `Referer`.
/// It is held in memory only, sent with the first registration on the page's own server, and never logged.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';

final claimTokenProvider = StateProvider<String?>((ref) => null);

bool _isClaim(String part) => part.split('=').first == 'claim';

/// The fragment's `&` parts, or none when it is a route of the app's own (`#/...`).
List<String> _fragmentParts(Uri page) =>
    page.fragment.isEmpty || page.fragment.startsWith('/')
    ? const []
    : page.fragment.split('&');

/// Whether [address] is a claim link, so an already open page knows to start over with it.
bool isClaimLink(Uri address) => _fragmentParts(address).any(_isClaim);

/// The token in [page], or null; [rewrite] gets the address without it, so it does not stay on screen.
///
/// `?claim=` is still read for links made before the token moved to the fragment.
/// Works on the raw text, because decoding all of it throws on an escape that is not UTF-8 and nothing would start.
String? takeClaimToken(Uri? page, void Function(Uri address) rewrite) {
  if (page == null) return null;
  final query = page.query.split('&');
  final fragment = _fragmentParts(page);
  final claims = [...query.where(_isClaim), ...fragment.where(_isClaim)];
  if (claims.isEmpty) return null;
  String? without(List<String> parts) {
    final rest = parts.where((part) => !_isClaim(part)).join('&');
    return rest.isEmpty ? null : rest;
  }

  rewrite(
    Uri(
      scheme: page.scheme,
      userInfo: page.userInfo,
      host: page.host,
      port: page.hasPort ? page.port : null,
      path: page.path,
      query: without(query),
      fragment: fragment.isEmpty
          ? (page.hasFragment ? page.fragment : null)
          : without(fragment),
    ),
  );
  return _decoded(claims.last.split('=').skip(1).join('='));
}

String? _decoded(String raw) {
  try {
    final token = Uri.decodeComponent(raw);
    return token.isEmpty ? null : token;
  } on ArgumentError {
    return null;
  } on FormatException {
    return null;
  }
}
