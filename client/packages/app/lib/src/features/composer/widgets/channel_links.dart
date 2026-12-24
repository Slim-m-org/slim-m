// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The two forms of a channel link: `#name` in a text field, `<#id>` on the wire.
///
/// Pure string logic. As with `@name`, a name typed in full links without
/// having been picked. A pick also records where it landed, which is what
/// keeps two same-named channels apart.
library;

import '../../channels/providers/linkable_channels.dart';
import 'composer_shortcode_convert.dart' show insideCode;

/// `#name` at [start] in a field's text stands for the channel [id].
class ChannelLink {
  const ChannelLink({
    required this.start,
    required this.name,
    required this.id,
  });

  final int start;
  final String name;
  final String id;

  int get end => start + name.length + 1;

  ChannelLink shifted(int by) =>
      ChannelLink(start: start + by, name: name, id: id);
}

final _token = RegExp(r'<#([0-9A-Fa-f-]{32,36})>');
final _wordChar = RegExp(r'[\p{L}\p{N}_-]', unicode: true);
final _opener = RegExp(r'[\s(*|~_]');

/// An issue number or a colour, which is left as typed unless it was picked.
final _numberOrColour = RegExp(
  r'^(\d+|(?=[a-f]*\d)([0-9a-f]{3}|[0-9a-f]{6}|[0-9a-f]{8}))$',
  caseSensitive: false,
);

bool looksLikeNumberOrColour(String text) => _numberOrColour.hasMatch(text);

/// Whether a name can end at [end] without running into more of a word.
bool _endsAt(String text, int end) {
  if (end >= text.length) return true;
  if (_wordChar.hasMatch(text[end])) return false;
  // `#v1.2` is not the channel `v1` and then a full stop.
  return text[end] != '.' ||
      end + 1 >= text.length ||
      !_wordChar.hasMatch(text[end + 1]);
}

/// A recorded link still stands while its text is whole and outside code.
bool _stands(String text, int start, String name) {
  final end = start + name.length + 1;
  if (end > text.length || text.substring(start, end) != '#$name') return false;
  if (start > 0 && _wordChar.hasMatch(text[start - 1])) return false;
  return _endsAt(text, end) && !insideCode(text, start);
}

/// Where a typed, never picked, `#` may begin a name.
bool _mayOpen(String text, int at) {
  if (at > 0 && !_opener.hasMatch(text[at - 1])) return false;
  // `](#part)` is an address within a page.
  if (at > 1 && text.substring(at - 2, at) == '](') return false;
  return !insideCode(text, at);
}

LinkableChannel? _typedAt(
  String text,
  int at,
  List<LinkableChannel> channels,
  Map<String, String> picked,
) {
  if (!_mayOpen(text, at)) return null;
  var length = 0;
  final named = <LinkableChannel>[];
  for (final channel in channels) {
    final end = at + 1 + channel.name.length;
    if (channel.name.length < length || end > text.length) continue;
    if (text.substring(at + 1, end).toLowerCase() !=
        channel.name.toLowerCase()) {
      continue;
    }
    if (!_endsAt(text, end)) continue;
    if (channel.name.length > length) named.clear();
    length = channel.name.length;
    named.add(channel);
  }
  if (named.isEmpty) return null;
  final name = named.first.name.toLowerCase();
  final chosen = picked[name];
  if (chosen == null && looksLikeNumberOrColour(name)) return null;
  return named.firstWhere((c) => c.id == chosen, orElse: () => named.first);
}

/// [text] as sent: each `#name` that means one of [channels] written `<#id>`.
/// Only the id goes out, never a name the field did not already hold.
String channelWireText(
  String text,
  List<LinkableChannel> channels, {
  List<ChannelLink> links = const [],
  Map<String, String> picked = const {},
}) {
  if (channels.isEmpty || !text.contains('#')) return text;
  final ids = {for (final c in channels) c.id};
  final out = StringBuffer();
  var copied = 0;
  for (var i = text.indexOf('#'); i >= 0; i = text.indexOf('#', i + 1)) {
    if (i < copied) continue;
    String? id;
    var end = i;
    for (final link in links) {
      if (link.start == i &&
          ids.contains(link.id) &&
          _stands(text, i, link.name)) {
        (id, end) = (link.id, link.end);
      }
    }
    if (id == null) {
      final typed = _typedAt(text, i, channels, picked);
      if (typed != null) (id, end) = (typed.id, i + 1 + typed.name.length);
    }
    if (id == null) continue;
    out
      ..write(text.substring(copied, i))
      ..write('<#$id>');
    copied = end;
  }
  out.write(text.substring(copied));
  return out.toString();
}

/// [content] as a field shows it, with the links that save it back unchanged.
/// A channel the reader cannot see stays `<#id>`, so its name never appears.
({String text, List<ChannelLink> links}) channelFieldText(
  String content,
  List<LinkableChannel> channels,
) {
  final names = {for (final c in channels) c.id: c.name};
  var text = content;
  final links = <ChannelLink>[];
  var shift = 0;
  for (final match in _token.allMatches(content)) {
    final id = match.group(1)!;
    final name = names[id];
    if (name == null) continue;
    final start = match.start + shift;
    final next = text.replaceRange(start, match.end + shift, '#$name');
    if (!_stands(next, start, name)) continue;
    text = next;
    links.add(ChannelLink(start: start, name: name, id: id));
    shift += name.length + 1 - (match.end - match.start);
  }
  return (text: text, links: links);
}

/// [links] after the field went from [before] to [after] with the caret now at
/// [caret]: ones the edit left alone, moved along with their text.
List<ChannelLink> shiftedChannelLinks(
  List<ChannelLink> links, {
  required String before,
  required String after,
  required int caret,
}) {
  final delta = after.length - before.length;
  var head = 0;
  final shortest = before.length < after.length ? before.length : after.length;
  while (head < shortest && before[head] == after[head]) {
    head++;
  }
  // Repeated text makes the diff ambiguous; the caret says where the edit ended.
  final typedFrom = caret - (delta > 0 ? delta : 0);
  if (caret >= 0 && typedFrom >= 0 && typedFrom < head) head = typedFrom;
  var tail = 0;
  while (tail < shortest - head &&
      before[before.length - 1 - tail] == after[after.length - 1 - tail]) {
    tail++;
  }
  return [
    for (final link in links)
      if (link.end <= head)
        link
      else if (link.start >= before.length - tail)
        link.shifted(delta),
  ];
}
