// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Typed text on its way to the server, one request at a time for each thing it was typed into.
///
/// An editor shows and reports text; this sends it. It outlives the editor, so closing one never loses what it held.
library;

import 'dart:async';

import 'package:slimm_api/api.dart' show LogTag, reportFailure;

/// Sends [text] and says whether the server took it; [held] is what the server holds under the same key, as far as is known.
typedef TextSend<T> = Future<bool> Function(T text, T? held);

/// What became of text that was waited for, without what was replaced or thrown away; [taken] when all of it was saved.
typedef TextAnswers<T> = ({bool taken, List<T> saved, List<T> refused});

/// One request's answer: [more] when newer text of the same key goes out next, [held] what the server holds now, as far as is known.
typedef TextSettled<T> = ({
  String key,
  T text,
  bool accepted,
  bool more,
  T? held,
});

class _Request<T extends Object> {
  _Request(this.text, this.send, {this.back});

  final T text;
  final TextSend<T> send;

  /// The typed text to show again when this is refused; none once the person threw it away.
  T? back;

  /// Set once the thing it was typed into was removed, so it is not tried again.
  bool gone = false;
}

/// Someone waiting for a line to end.
class _Asker<T extends Object> {
  final _answer = Completer<({String key, T? text, bool taken})>();

  /// Whether other text than there was when it asked was submitted, or that text was thrown away.
  bool changedSince = false;

  Future<({String key, T? text, bool taken})> get answer => _answer.future;

  /// Tells whether its [text] was [taken], as it was sent last.
  void tell(String key, T? text, {required bool taken}) => _answer.complete(
    changedSince
        ? (key: key, text: null, taken: false)
        : (key: key, text: text, taken: taken),
  );
}

class _Line<T extends Object> {
  _Request<T>? next;
  _Request<T>? sending;

  /// What the server holds: the text taken last, or the one the first of these replaces.
  T? held;
  T? refused;
  bool running = false;

  /// Told, once nothing is running, whether the text there was when each asked was taken.
  final askers = <_Asker<T>>[];

  bool get isEmpty => !running && next == null && refused == null;

  /// Puts [request] in the place of what waits.
  void replace(_Request<T>? request) {
    if (next != null || request != null) _changed();
    next = request;
  }

  /// Newer text is held elsewhere or none is wanted: nothing waiting is sent, and what is running brings nothing back.
  void drop() {
    _changed();
    next = null;
    sending?.back = null;
  }

  void _changed() {
    for (final asker in askers) {
      asker.changedSince = true;
    }
  }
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

  /// Whether the request running for [key] is to stop trying.
  bool stopped(String key) => ended || (_lines[key]?.sending?.gone ?? false);

  /// For each wait still open, the keys that got newer text since it began.
  final _newer = <Set<String>>{};

  /// Sends [text] at once, or after the request already running for [key]; only the newest waiting text goes out.
  ///
  /// [held] is what the server holds now, which counts only while nothing of [key] is on its way.
  /// Text not [typed], such as a ticked box, does not come back when it is refused; the typed text it replaced does.
  /// Text [movedFrom] another key goes on in the place of what runs there, so who waits for that waits for this.
  void submit(
    String key,
    T text,
    TextSend<T> send, {
    T? held,
    bool typed = true,
    String? movedFrom,
  }) {
    if (ended) return;
    if (movedFrom == null) {
      for (final since in _newer) {
        since.add(key);
      }
    }
    final line = _lines.putIfAbsent(key, _Line<T>.new);
    // A ticked box is no newer version of text that still waits to be shown again.
    if (typed) line.refused = null;
    if (!line.running) line.held = held;
    final sending = line.sending;
    if (sending != null && _says(sending.text, text)) {
      if (typed) sending.back = sending.text;
      return line.replace(null);
    }
    final back = typed ? text : (line.next ?? sending)?.back;
    line.replace(_Request(text, send, back: back));
    if (_lines[movedFrom]?.askers case final waiting?) {
      line.askers.addAll(waiting);
      waiting.clear();
    }
    if (!line.running) unawaited(_run(key, line));
  }

  /// Completes once every text on its way that [counts] is answered for, with what was not replaced or thrown away since; not taken when some of it was, or was refused.
  /// Null when there is none.
  Future<TextAnswers<T>>? settled(bool Function(T text) counts) {
    final answers = <Future<({String key, T? text, bool taken})>>[];
    final newer = <String>{};
    for (final line in _lines.values) {
      final text = (line.next ?? line.sending)?.text;
      if (text == null || !counts(text)) continue;
      final asker = _Asker<T>();
      line.askers.add(asker);
      answers.add(asker.answer);
    }
    if (answers.isEmpty) return null;
    _newer.add(newer);
    return Future.wait(answers).then((all) {
      _newer.remove(newer);
      return (
        taken: all.every((a) => a.taken),
        saved: [
          for (final a in all)
            if (a.taken && !newer.contains(a.key)) ?a.text,
        ],
        refused: [
          for (final a in all)
            if (!a.taken) ?a.text,
        ],
      );
    });
  }

  bool _says(T a, T b) => _same?.call(a, b) ?? a == b;

  /// The newest text of [key] the server has not answered for yet.
  T? onItsWay(String key) => (_lines[key]?.next ?? _lines[key]?.sending)?.text;

  /// Whether the newest text of [key] on its way is shown again when it is refused.
  bool comesBack(String key) =>
      (_lines[key]?.next ?? _lines[key]?.sending)?.back != null;

  /// Text waiting for the request before it.
  Iterable<({String key, T text})> get queued sync* {
    for (final MapEntry(:key, value: line) in [..._lines.entries]) {
      if (line.next?.text case final text?) yield (key: key, text: text);
    }
  }

  /// Someone else changed what the server holds under [key] while newer text waits.
  void rebase(String key, T held) => _lines[key]?.held = held;

  /// Everything refused and not shown again yet, the text typed last at the end.
  Iterable<({String key, T text})> get refused sync* {
    for (final MapEntry(:key, value: line) in [..._lines.entries]) {
      if (line.refused case final text?) yield (key: key, text: text);
    }
  }

  /// Hands [key]'s refused text to an editor, which holds it from here on; with [only], none but that very text.
  T? takeRefused(String key, {T? only}) {
    final line = _lines[key];
    final text = line?.refused;
    if (only != null && !identical(text, only)) return null;
    line?.refused = null;
    _drop(key);
    return text;
  }

  /// Puts back text no editor can hold right now; it is shown again like refused text, and not sent.
  /// It is newer than what [key] still has on its way, which it replaces.
  void keep(String key, T text) {
    if (ended) return;
    // Put last, as the text typed last.
    final line = _lines.remove(key) ?? _Line<T>();
    _lines[key] = line
      ..drop()
      ..refused = text;
  }

  /// The person threw [key]'s text away: nothing waiting is sent, and the running request brings nothing back.
  /// Returns the newest of it that was typed. With [gone] the running request is not tried again either.
  T? forget(String key, {bool gone = false}) {
    final line = _lines[key];
    if (line == null) return null;
    final newest = line.next?.back ?? line.refused ?? line.sending?.back;
    if (gone) line.sending?.gone = true;
    line
      ..drop()
      ..refused = null;
    _drop(key);
    return newest;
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
    var taken = false;
    T? last;
    // Never inside the caller: a closing pane submits while its widgets are being taken down.
    await null;
    while (line.next != null && !ended) {
      final request = line.sending = line.next!;
      line.next = null;
      last = request.text;
      taken = await _send(request.send, request.text, line.held);
      if (!ended) _settle(key, line, request, accepted: taken);
    }
    for (final asker in line.askers) {
      asker.tell(key, last, taken: taken);
    }
    line
      ..askers.clear()
      ..next = null
      ..held = null
      ..running = false;
    _drop(key);
  }

  void _settle(
    String key,
    _Line<T> line,
    _Request<T> request, {
    required bool accepted,
  }) {
    line.sending = null;
    if (accepted) line.held = request.text;
    final held = line.held;
    final more = line.next != null;
    final back = request.back;
    final lost = back != null && (held == null || !_says(back, held));
    if (!accepted && !more && lost) line.refused ??= back;
    for (final listener in [..._listeners]) {
      listener((
        key: key,
        text: request.text,
        accepted: accepted,
        more: more,
        held: held,
      ));
    }
  }

  Future<bool> _send(TextSend<T> send, T text, T? held) async {
    try {
      return await send(text, held);
    } on Object catch (error, stack) {
      reportFailure(LogTag.ui, 'send typed text', error, stack);
      return false;
    }
  }
}
