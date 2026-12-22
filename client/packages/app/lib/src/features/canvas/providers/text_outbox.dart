// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Typed text on its way to the server, one request at a time for each thing it was typed into.
///
/// An editor shows and reports text; this sends it. It outlives the editor, so closing one never loses what it held.
library;

import 'dart:async';

import 'package:slimm_api/api.dart' show LogTag, reportFailure;

/// Sends [text] and says whether the server took it; [accepted] is the text of the same key taken just before, if any.
typedef TextSend<T> = Future<bool> Function(T text, T? accepted);

/// One request's answer: [more] when newer text of the same key goes out next.
typedef TextSettled<T> = ({String key, T text, bool accepted, bool more});

class _Line<T extends Object> {
  ({T text, TextSend<T> send})? next;
  T? sending;
  T? accepted;
  T? refused;

  /// Set when the person threw the text away while it was being sent, so a refusal does not bring it back.
  bool forgotten = false;
  bool running = false;

  bool get isEmpty => !running && next == null && refused == null;
}

/// Holds the latest text of each key until the server takes it, an editor shows it again, or the account ends.
class TextOutbox<T extends Object> {
  TextOutbox({bool Function()? isCurrent, bool Function(T a, T b)? same})
    : _isCurrent = isCurrent,
      _same = same;

  /// Whether two texts say the same, so one already being sent is not sent again.
  final bool Function(T a, T b)? _same;

  /// Whether the account that typed this is still the one signed in.
  final bool Function()? _isCurrent;
  final _lines = <String, _Line<T>>{};
  final _listeners = <void Function(TextSettled<T> settled)>[];
  bool _ended = false;

  /// True once nothing more may be sent, which a request being retried has to ask too.
  bool get ended => _ended || !(_isCurrent?.call() ?? true);

  /// Sends [text] at once, or after the request already running for [key]; only the newest waiting text goes out.
  void submit(String key, T text, TextSend<T> send) {
    if (ended) return;
    final line = _lines.putIfAbsent(key, _Line<T>.new)..refused = null;
    final sending = line.sending;
    if (sending != null && (_same?.call(sending, text) ?? sending == text)) {
      line
        ..next = null
        ..forgotten = false;
      return;
    }
    line.next = (text: text, send: send);
    if (!line.running) unawaited(_run(key, line));
  }

  /// The newest text of [key] the server has not answered for yet.
  T? onItsWay(String key) => _lines[key]?.next?.text ?? _lines[key]?.sending;

  /// Everything refused and not shown again yet.
  Iterable<({String key, T text})> get refused sync* {
    for (final MapEntry(:key, value: line) in [..._lines.entries]) {
      if (line.refused case final text?) yield (key: key, text: text);
    }
  }

  /// Hands [key]'s refused text to an editor, which holds it from here on.
  T? takeRefused(String key) {
    final line = _lines[key];
    final text = line?.refused;
    line?.refused = null;
    _drop(key);
    return text;
  }

  /// Puts back text no editor can hold right now; it is shown again like refused text, and not sent.
  void keep(String key, T text) {
    if (ended) return;
    _lines.putIfAbsent(key, _Line<T>.new).refused = text;
  }

  /// The person threw [key]'s text away: nothing waiting is sent, and the running request brings nothing back.
  void forget(String key) {
    final line = _lines[key];
    if (line == null) return;
    line
      ..next = null
      ..refused = null
      ..forgotten = line.sending != null;
    _drop(key);
  }

  void addListener(void Function(TextSettled<T> settled) listener) =>
      _listeners.add(listener);

  void removeListener(void Function(TextSettled<T> settled) listener) =>
      _listeners.remove(listener);

  /// The account signed out or left: nothing held here is sent or shown any more.
  void end() {
    _ended = true;
    _lines.clear();
    _listeners.clear();
  }

  void _drop(String key) {
    if (_lines[key]?.isEmpty ?? false) _lines.remove(key);
  }

  Future<void> _run(String key, _Line<T> line) async {
    line.running = true;
    // Never inside the caller: a closing pane submits while its widgets are being taken down.
    await null;
    while (line.next != null && !ended) {
      final (:text, :send) = line.next!;
      line
        ..next = null
        ..sending = text
        ..forgotten = false;
      final accepted = await _send(send, text, line.accepted);
      if (ended) return;
      line.sending = null;
      if (accepted) line.accepted = text;
      final more = line.next != null;
      if (!accepted && !more && !line.forgotten) line.refused ??= text;
      for (final listener in [..._listeners]) {
        listener((key: key, text: text, accepted: accepted, more: more));
      }
    }
    line
      ..accepted = null
      ..running = false;
    _drop(key);
  }

  Future<bool> _send(TextSend<T> send, T text, T? accepted) async {
    try {
      return await send(text, accepted);
    } on Object catch (error, stack) {
      reportFailure(LogTag.ui, 'send typed text', error, stack);
      return false;
    }
  }
}
