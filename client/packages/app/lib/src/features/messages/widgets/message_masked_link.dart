// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// `[words](address)`, drawn only where [parseInline] is told to: by bots,
/// webhooks and in what was copied from elsewhere (decision 0138, addition).
library;

import '../../../hidden_characters.dart';
import '../../../widgets/link_destination.dart';
import 'message_inline_nodes.dart';

/// Up to here a `[` is searched for its end; an embed's description is as long.
const _maxLabel = 1000;

final _target = RegExp(
  r'\((?:<(https?://[^\s<>]+)>|(https?://[^\s<>]+?))(?:\s+"[^"\n]*")?\)',
);
final _hostLike = RegExp(
  r'(?:[\p{L}\p{N}_-]+\.)+\p{L}[\p{L}\p{N}-]+|(?:[0-9]+\.){3}[0-9]+',
  unicode: true,
);

/// What some scripts write where a host has its dot.
final _otherDots = RegExp('[\u3002\uFF0E\uFF61\u2024]');

/// The masked link opening at [at], where `s[at] == '['`. [parse] reads its words.
({InlineNode node, int end})? maskedLinkAt(
  String s,
  int at,
  List<InlineNode> Function(String) parse,
) {
  final close = _labelEnd(s, at);
  if (close == -1) return null;
  final target = _targetAt(s, close + 1);
  if (target == null) return null;
  final (:url, :end) = target;
  if (destinationHostOf(url) == null) return null;
  final said = parse(s.substring(at + 1, close));
  if (said.any(_hides)) return null;
  final words = _each(said);
  final node = _saysAnotherPlace(words.map(_plain).join(), url)
      ? InlineLink(url)
      : InlineMaskedLink(words, url);
  return (node: node, end: end);
}

/// The `]` that belongs to the `[` at [at], or -1.
int _labelEnd(String s, int at) {
  final stop = at + _maxLabel < s.length ? at + _maxLabel : s.length;
  var depth = 0;
  for (var i = at; i < stop; i++) {
    switch (s[i]) {
      case '\n':
        return -1;
      case r'\':
        i++;
      case '[':
        depth++;
      case ']':
        if (--depth == 0) return i;
    }
  }
  return -1;
}

({String url, int end})? _targetAt(String s, int at) {
  final match = _target.matchAsPrefix(s, at);
  if (match == null) return null;
  final bracketed = match.group(1);
  if (bracketed != null) return (url: bracketed, end: match.end);
  // The address may hold pairs of its own: https://.../Dart_(language)
  var url = match.group(2)!;
  var end = match.end;
  while (_count(url, '(') > _count(url, ')') && end < s.length) {
    final more = RegExp(r'[^\s<>()]*\)').matchAsPrefix(s, end);
    if (more == null || !s.startsWith(url, at + 1)) break;
    url = s.substring(at + 1, more.end - 1);
    end = more.end;
  }
  return (url: url, end: end);
}

int _count(String s, String char) => char.allMatches(s).length;

/// Whether a spoiler is in [node]: as the words of a link it would be open.
bool _hides(InlineNode node) => switch (node) {
  InlineSpoiler() => true,
  InlineBold(:final children) ||
  InlineItalic(:final children) ||
  InlineStrikethrough(:final children) => children.any(_hides),
  _ => false,
};

/// The words of a link lead to one place, so nothing in them is a link.
InlineNode _withoutLinks(InlineNode node) => switch (node) {
  InlineText() || InlineEmoji() || InlineTime() => node,
  InlineBold(:final children) => InlineBold(_each(children)),
  InlineItalic(:final children) => InlineItalic(_each(children)),
  InlineStrikethrough(:final children) => InlineStrikethrough(_each(children)),
  _ => InlineText(_plain(node)),
};

List<InlineNode> _each(List<InlineNode> nodes) => [
  for (final node in nodes) _withoutLinks(node),
];

String _plain(InlineNode node) => switch (node) {
  InlineText(:final text) || InlineCode(:final text) => text,
  InlineMention(:final raw) ||
  InlineEmoji(:final raw) ||
  InlineMessageLink(:final raw) => raw,
  InlineRoleMention(:final name) => '@$name',
  InlineChannelMention() => '#channel',
  InlineLink(:final url) || InlineMaskedLink(:final url) => url,
  InlineTime() => 'time',
  InlineBold(:final children) ||
  InlineItalic(:final children) ||
  InlineStrikethrough(:final children) ||
  InlineSpoiler(:final children) => children.map(_plain).join(),
};

/// Whether [words] are nothing to see, or read as an address that is not [url].
bool _saysAnotherPlace(String words, String url) {
  final seen = visibleText(words).replaceAll(_otherDots, '.').toLowerCase();
  if (seen.isEmpty) return true;
  if (seen.contains('://')) return seen != url.toLowerCase();
  final host = _bare(destinationHostOf(url)!.toLowerCase());
  return _hostLike
      .allMatches(seen)
      .any((match) => _bare(match.group(0)!) != host);
}

String _bare(String host) => host.startsWith('www.') ? host.substring(4) : host;
