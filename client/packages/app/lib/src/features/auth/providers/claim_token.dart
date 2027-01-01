// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The owner's links, read once and then taken out of the address bar and history: `#claim=`
/// (`SLIMM_CLAIM_TOKEN`), with `&from=` for where their group is now, and `#reset=` with a reset code.
///
/// A fragment never leaves the browser, so these are in no proxy log and no `Referer`.
/// They are held in memory only, used on the page's own server, and never logged.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';

final claimTokenProvider = StateProvider<String?>((ref) => null);

/// `discord` or `slack`, when the owner said before they came here where their group is.
final groupComesFromProvider = StateProvider<String?>((ref) => null);

/// The reset code of a link, until the form for a new password opened with it.
final resetLinkProvider = StateProvider<String?>((ref) => null);

typedef OwnerLink = ({String? claim, String? from, String? reset});

String _nameOf(String part) => part.split('=').first;

bool _isClaim(String part) => _nameOf(part) == 'claim';

bool _isReset(String part) => _nameOf(part) == 'reset';

/// The fragment's `&` parts, or none when it is a route of the app's own (`#/...`).
List<String> _fragmentParts(Uri page) =>
    page.fragment.isEmpty || page.fragment.startsWith('/')
    ? const []
    : page.fragment.split('&');

/// Whether [address] is an owner's link, so an already open page knows to start over with it.
bool isOwnerLink(Uri address) =>
    _fragmentParts(address).any((part) => _isClaim(part) || _isReset(part));

/// What [page] carries for the owner; [rewrite] gets the address without it, so it does not stay on screen.
///
/// `?claim=` is still read for links made before the token moved to the fragment.
/// Works on the raw text, because decoding all of it throws on an escape that is not UTF-8 and nothing would start.
OwnerLink takeOwnerLink(Uri? page, void Function(Uri address) rewrite) {
  const nothing = (claim: null, from: null, reset: null);
  if (page == null) return nothing;
  final query = page.query.split('&');
  final fragment = _fragmentParts(page);
  final claims = [...query.where(_isClaim), ...fragment.where(_isClaim)];
  final resets = fragment.where(_isReset).toList();
  if (claims.isEmpty && resets.isEmpty) return nothing;
  bool isFrom(String part) => claims.isNotEmpty && _nameOf(part) == 'from';
  final from = fragment.where(isFrom).toList();
  String? without(List<String> parts, bool Function(String part) taken) {
    final rest = parts.where((part) => !taken(part)).join('&');
    return rest.isEmpty ? null : rest;
  }

  rewrite(
    Uri(
      scheme: page.scheme,
      userInfo: page.userInfo,
      host: page.host,
      port: page.hasPort ? page.port : null,
      path: page.path,
      query: without(query, _isClaim),
      fragment: fragment.isEmpty
          ? (page.hasFragment ? page.fragment : null)
          : without(
              fragment,
              (part) => _isClaim(part) || _isReset(part) || isFrom(part),
            ),
    ),
  );
  return (claim: _last(claims), from: _last(from), reset: _last(resets));
}

String? _last(List<String> parts) =>
    parts.isEmpty ? null : _decoded(parts.last.split('=').skip(1).join('='));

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
