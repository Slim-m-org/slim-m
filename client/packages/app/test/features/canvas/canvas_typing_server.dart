// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The server behind the typed-text tests: the modelled canvas store over HTTP, where a test holds back, refuses or loses each request that carries text.
library;

import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:slimm_api/api.dart' as api;

import '../../support/canvas_fuzz_server.dart';
import '../../support/canvas_fuzz_world.dart' show SocketLikeFailure, jsonOf;
import 'canvas_pane_harness.dart';

/// One placement or edit as the server received it.
class SentText {
  SentText(this.kind, this.id, this.text, this.requestId);

  /// `place` or `edit`.
  final String kind;
  final String id;
  final String? text;

  /// The same for every try of one request.
  final String requestId;

  @override
  String toString() => '$kind ${id.length > 8 ? 'new' : id} "$text"';
}

/// The person at the keyboard, and someone else with every right.
const _me = 'me';
const _other = 'other';

class TypingServer {
  TypingServer(this.fixture) {
    fixture.routes = _answer;
    model = FuzzServer(channelId: 'c1', publish: _publish)
      ..forgetsPurged = true
      ..moderators.addAll([_me, _other]);
    for (final held in fixture.objects) {
      _place(held);
    }
    _late.clear();
  }

  final CanvasPaneFixture fixture;
  late final FuzzServer model;

  /// Every try of every request that carries text.
  final sent = <SentText>[];

  /// The status for a request, awaited before it counts, so a test can hold it back; 201 when unset, and [unheard] loses it.
  FutureOr<int> Function(SentText request)? reply;

  /// The status a request never answered gets.
  static const unheard = 0;

  /// Awaited once a request was accepted; false loses the reply.
  FutureOr<bool> Function(SentText request)? answered;

  /// Runs once a new object is on the board, just before its reply is sent.
  void Function(SentText request)? landed;

  /// The status a delete is answered with once it is let through; anything but 200 refuses it.
  Future<int> Function()? purgeReply;

  /// Asked once a delete was done; false loses the reply.
  bool Function()? purgeAnswered;

  /// Holds back what the feed read when it is set.
  Completer<void>? feedReply;

  /// The ids this device asked to delete for good.
  final purged = <String>[];

  /// The texts the server stored, each time it did.
  final saved = <String?>[];

  /// While set, what changes reaches nobody until [deliver].
  bool holdsFrames = false;
  final _late = <api.ServerEvent>[];

  Iterable<FuzzObject> get objects => model.liveObjects;

  Map<String, dynamic>? propsOf(String id) {
    final held = model.objects[id];
    return held != null && held.live ? held.props : null;
  }

  String? textOf(String id) => propsOf(id)?['text'] as String?;

  Map<String, String> get textsById => {
    for (final o in objects) o.id: o.props['text'] as String,
  };

  List<String> get texts => [
    for (final o in objects) o.props['text'] as String,
  ];

  void _publish(api.ServerEvent event) {
    _late.add(event);
    if (!holdsFrames) deliver();
  }

  /// Sends the changes held back, in the order they were made.
  void deliver() {
    _late
      ..forEach(fixture.events.add)
      ..clear();
  }

  ({FuzzObject object, bool fresh}) _place(Map<String, dynamic> body) =>
      model.place(
        _me,
        body['id'] as String,
        body['kind'] as String,
        (body['x'] as num).toDouble(),
        (body['y'] as num).toDouble(),
        (body['w'] as num).toDouble(),
        (body['h'] as num).toDouble(),
        {...body['props'] as Map<String, dynamic>},
      );

  /// A placement of note [id], or of an object [like] another, that landed although its reply said otherwise, which this device has not heard of.
  void landUnheard(String id, String text, {String like = 'X'}) {
    final model = this.model.objects[like]!.toJson();
    _place({
      ...model,
      'id': id,
      'props': {...model['props'] as Map<String, dynamic>, 'text': text},
    });
  }

  /// Someone else erases [id], which an undo can bring back.
  void erase(String id) => model.submit(_other, {
    'id': 'erase-${model.head}',
    'kind': 'remove',
    'object_ids': [id],
  });

  /// Someone else deletes [id] for good.
  void remove(String id) => model.purge(_other, true, id);

  Future<http.Response?> _answer(http.Request request) async {
    final path = request.url.path;
    final objects = path.endsWith('/canvas/objects');
    if (request.method == 'GET') {
      if (objects && fixture.viewportStatus == 200) {
        return jsonOf(model.viewport(request.url.queryParameters));
      }
      if (path.endsWith('/canvas/ops') && !fixture.opsReset) {
        final query = request.url.queryParameters;
        final page = model.feed(int.parse(query['after_seq']!), 200);
        await feedReply?.future;
        return jsonOf(page);
      }
      return null;
    }
    try {
      if (request.method == 'DELETE' && path.contains('/canvas/objects/')) {
        return await _purge(request.url.pathSegments.last);
      }
      if (!objects && !path.endsWith('/canvas/ops')) return null;
      final body = jsonDecode(request.body) as Map<String, dynamic>;
      return objects ? await _placed(body) : await _changed(body);
    } on FuzzRefusal catch (refusal) {
      return jsonOf({'error': refusal.message}, refusal.status);
    }
  }

  Future<void> _receive(SentText request) async {
    sent.add(request);
    final status = await reply?.call(request) ?? 201;
    // The server answers a request it already took the way it did then.
    if (status == 409 && _took(request)) return;
    if (status == unheard) throw const SocketLikeFailure();
    if (status != 201) throw FuzzRefusal(status, 'no');
  }

  bool _took(SentText request) => request.kind == 'place'
      ? propsOf(request.id) != null
      : model.opById.containsKey(request.requestId);

  Future<void> _answerTo(SentText request) async {
    if (!(await answered?.call(request) ?? true)) {
      throw const SocketLikeFailure();
    }
  }

  Future<http.Response> _placed(Map<String, dynamic> body) async {
    final id = body['id'] as String;
    final props = body['props'] as Map<String, dynamic>;
    final request = SentText('place', id, props['text'] as String?, id);
    await _receive(request);
    final (:object, :fresh) = _place(body);
    final reply = object.toJson();
    if (fresh) saved.add(request.text);
    if (landed case final landed? when fresh) {
      landed(request);
      // What it changed reaches the board ahead of the reply.
      await Future<void>.delayed(const Duration(milliseconds: 1));
    }
    await _answerTo(request);
    return jsonOf(reply, 201);
  }

  Future<http.Response> _changed(Map<String, dynamic> body) async {
    final text = (body['props'] as Map<String, dynamic>?)?['text'] as String?;
    if (body['kind'] != 'edit' || text == null) {
      return jsonOf(model.submit(_me, body).toJson(), 201);
    }
    final request = SentText(
      'edit',
      body['object_id'] as String,
      text,
      body['id'] as String,
    );
    await _receive(request);
    final result = model.submit(_me, body);
    if (result.fresh && result.affected > 0) saved.add(text);
    await _answerTo(request);
    return jsonOf(result.toJson(), 201);
  }

  /// The person deletes [id] themselves; an object the server never had is not found.
  Future<http.Response> _purge(String id) async {
    purged.add(id);
    final status = await purgeReply?.call() ?? 200;
    if (status != 200) throw FuzzRefusal(status, 'no');
    final row = model.purge(_me, true, id).toJson();
    if (!(purgeAnswered?.call() ?? true)) throw const SocketLikeFailure();
    return jsonOf(row);
  }
}
