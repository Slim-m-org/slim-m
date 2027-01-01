// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The people a copied text names, put into the text as tokens for the parser:
/// a name can hold any sign, so it must not be read as markup.
library;

import 'package:slimm_api/api.dart' as api;

const _open = '\u{FDD0}';
const _close = '\u{FDD1}';
final _strays = RegExp('[$_open$_close]');
final _token = RegExp('$_open([0-9A-Za-z-]+)\\.([0-9a-f]*)$_close');

/// What somebody is called now, or null while that is not known.
typedef NameOf = String? Function(String userId);

/// [content] with everybody in [mentions] as a token that [personTokenAt]
/// reads, by the name in the text unless [nameOf] knows a newer one. A piece
/// that [content] does not have in its place is left as it is.
String withPeople(
  String content,
  List<api.CopiedMention> mentions, {
  NameOf? nameOf,
}) {
  final text = content.replaceAll(_strays, '\u{FFFD}');
  final out = StringBuffer();
  var from = 0;
  for (final one in mentions) {
    if (one.start < from || one.start > text.length) continue;
    if (one.text.isEmpty || !text.startsWith(one.text, one.start)) continue;
    final name = nameOf?.call(one.userId) ?? _nameIn(one.text);
    out
      ..write(text.substring(from, one.start))
      ..write('$_open${one.userId}.${_hex(name)}$_close');
    from = one.start + one.text.length;
  }
  return from == 0 ? text : (out..write(text.substring(from))).toString();
}

/// [text] with every token as its name, for what shows or searches it as it
/// stands: code, an address, a search hit.
String withoutTokens(String text) => text.contains(_open)
    ? text.replaceAllMapped(_token, (match) => '@${_fromHex(match.group(2)!)}')
    : text;

/// Where in [text] the sign stands that is at [at] in [withoutTokens] of it; the
/// start of the token for one inside a name.
int placeWithTokens(String text, int at) {
  var from = 0;
  var left = at;
  for (final match in _token.allMatches(text)) {
    left -= match.start - from;
    if (left <= 0) return match.start + left;
    left -= 1 + _fromHex(match.group(2)!).length;
    if (left < 0) return match.start;
    from = match.end;
  }
  return from + left;
}

/// The person whose token opens at [at], and where it ends.
({String userId, String name, int end})? personTokenAt(String text, int at) {
  final match = _token.matchAsPrefix(text, at);
  if (match == null) return null;
  return (
    userId: match.group(1)!,
    name: _fromHex(match.group(2)!),
    end: match.end,
  );
}

/// Without the sign that keeps it from calling anybody.
String _nameIn(String text) => switch (text) {
  _ when text.startsWith(r'\@') => text.substring(2),
  _ when text.startsWith('@') => text.substring(1),
  // A number of Discord's, from before anybody knew whose it is.
  _ => 'somebody',
};

String _hex(String name) => [
  for (final unit in name.codeUnits) unit.toRadixString(16).padLeft(4, '0'),
].join();

String _fromHex(String hex) => String.fromCharCodes([
  for (var i = 0; i + 4 <= hex.length; i += 4)
    int.parse(hex.substring(i, i + 4), radix: 16),
]);
