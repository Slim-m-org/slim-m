// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A Space server for replaying what the app asks for at waking: it counts every request, refuses an
/// expired token with a 401 and an emptied budget with a 429 and a `Retry-After`, as the real one does.
library;

import 'dart:async';
import 'dart:convert';

import 'package:clock/clock.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:web_socket_channel/web_socket_channel.dart';

/// The budgets of `crates/slimm-server/src/ratelimit/class/budget.rs`: burst and refill a second.
const _budgets = <String, (double, double)>{
  'authedRead': (40, 8),
  'write': (30, 5),
  'module': (40, 8),
  'asset': (150, 25),
  'read': (20, 2),
  'refresh': (10, 0.5),
  'ticket': (10, 1),
};

String _classOf(http.Request request) {
  final path = request.url.path;
  if (path == '/version' || path == '/identity/proof') return 'read';
  if (path == '/auth/refresh') return 'refresh';
  if (path == '/auth/ws-ticket') return 'ticket';
  if (path.startsWith('/space/dock/slots')) return 'module';
  if (path == '/space/icon' || path.endsWith('/avatar')) return 'asset';
  return request.method == 'GET' ? 'authedRead' : 'write';
}

typedef Served = ({
  DateTime at,
  String method,
  String path,
  String route,
  int status,
});

class WakeUpServer {
  WakeUpServer({
    required this.voiceChannels,
    this.textChannels = 4,
    this.latency = const Duration(milliseconds: 60),
  });

  static const me = 'u-me';
  static const lapsed = 'lapsed-access';

  final int voiceChannels;
  final int textChannels;
  Duration latency;

  /// The only access token the server takes; a waking app holds [lapsed].
  String access = 'fresh-access-0';
  int _rotations = 0;

  final served = <Served>[];
  final sockets = <WakeUpSocket>[];

  /// Answers in place of the usual reply, null to leave it alone.
  FutureOr<http.Response?> Function(http.Request request)? intercept;

  /// Answers every request while nothing behind it is running: no token is checked and no budget spent.
  http.Response Function()? away;

  /// Who is in each voice channel, by channel id.
  final inCall = <String, List<String>>{};

  final _tokens = <String, (double, DateTime)>{};

  List<api.Channel> get channels => [
    for (var i = 0; i < textChannels; i++)
      api.Channel(id: 'text-$i', name: 'text $i', kind: 'text', createdAt: 0),
    for (var i = 0; i < voiceChannels; i++)
      api.Channel(id: 'voice-$i', name: 'room $i', kind: 'voice', createdAt: 0),
  ];

  static api.TokenPair get lapsedPair => api.TokenPair(
    userId: me,
    accessToken: lapsed,
    refreshToken: 'refresh-0',
    accessExpiresAt: DateTime.now()
        .subtract(const Duration(hours: 3))
        .millisecondsSinceEpoch,
  );

  void _rotate() => access = 'fresh-access-${++_rotations}';

  /// The token [session] holds runs out, as after a night asleep.
  void lapse(api.SessionStore session) {
    _rotate();
    session.adopt(lapsedPair);
  }

  api.SlimmApi client(api.SessionStore session) => _WakeUpApi(this, session);

  Map<String, int> get byRoute {
    final counts = <String, int>{};
    for (final s in served) {
      final key = '${s.method} ${s.route}';
      counts[key] = (counts[key] ?? 0) + 1;
    }
    return counts;
  }

  int withStatus(int status) => served.where((s) => s.status == status).length;

  /// The paths read more than once, with how often.
  Map<String, int> get readAgain {
    final counts = <String, int>{};
    for (final s in served) {
      if (s.method == 'GET') counts[s.path] = (counts[s.path] ?? 0) + 1;
    }
    return counts..removeWhere((_, n) => n < 2);
  }

  int timesAsked(String path) => served.where((s) => s.path == path).length;

  /// Leaves the account no reads, as its other devices can.
  void spendReads() => _tokens['authedRead'] = (0, clock.now());

  Duration? _charge(String kind) {
    final (burst, refill) = _budgets[kind]!;
    final now = clock.now();
    final (left, at) = _tokens[kind] ?? (burst, now);
    final elapsed = now.difference(at).inMicroseconds / 1e6;
    final tokens = (left + elapsed * refill).clamp(0, burst).toDouble();
    if (tokens >= 1) {
      _tokens[kind] = (tokens - 1, now);
      return null;
    }
    _tokens[kind] = (tokens, now);
    final seconds = ((1 - tokens) / refill).ceil();
    return Duration(seconds: seconds < 1 ? 1 : seconds);
  }

  Future<http.Response> _answer(http.Request request) async {
    await Future<void>.delayed(latency ~/ 2);
    final response = await _reply(request);
    served.add((
      at: clock.now(),
      method: request.method,
      path: request.url.path,
      route: request.url.path.replaceFirst(
        RegExp(r'^/channels/[^/]+'),
        '/channels/{id}',
      ),
      status: response.statusCode,
    ));
    await Future<void>.delayed(latency ~/ 2);
    return response;
  }

  Future<http.Response> _reply(http.Request request) async {
    if (away case final away?) return away();
    final path = request.url.path;
    final open = path == '/version' || path == '/auth/refresh';
    if (!open && request.headers['authorization'] != 'Bearer $access') {
      return _json(401, {'error': 'token expired', 'code': 'token_expired'});
    }
    final wait = _charge(_classOf(request));
    if (wait != null) {
      return http.Response(
        jsonEncode({
          'error': 'rate limited',
          'retry_after_seconds': wait.inSeconds,
        }),
        429,
        headers: {
          'content-type': 'application/json',
          'retry-after': '${wait.inSeconds}',
        },
      );
    }
    final other = await intercept?.call(request);
    if (other != null) return other;
    if (path == '/auth/refresh') {
      _rotate();
      return _json(200, {
        'user_id': me,
        'access_token': access,
        'refresh_token': 'refresh-$_rotations',
        'access_expires_at': DateTime.now()
            .add(const Duration(minutes: 15))
            .millisecondsSinceEpoch,
      });
    }
    if (path.endsWith('/voice/token')) {
      return _json(200, {
        'url': 'wss://sfu.example.com',
        'room': 'room',
        'token': 'jwt',
        'expires_at': 0,
        'can_publish': true,
      });
    }
    if (request.method == 'PUT' || request.method == 'DELETE') {
      return http.Response('', 204);
    }
    return _json(200, _body(path));
  }

  Object _body(String path) {
    final channel = RegExp(r'^/channels/([^/]+)/(.+)$').firstMatch(path);
    if (channel != null) {
      return switch (channel[2]) {
        'voice/roster' => {'participants': _participants(channel[1]!)},
        'permissions' => {'permissions': _everything},
        'read' => {'last_read_seq': 0, 'latest_seq': 0, 'unread': 0},
        _ => const <Object>[],
      };
    }
    return switch (path) {
      '/voice/rosters' => {
        'channels': [
          for (final c in channels.where((c) => c.kind == 'voice'))
            {'channel_id': c.id, 'participants': _participants(c.id)},
        ],
      },
      '/version' => {'name': 'slim-m', 'version': '0.138.0', 'protocol': 1},
      '/me' => {
        'id': me,
        'username': 'me',
        'display_name': 'Me',
        'created_at': 0,
        'permissions': _everything,
        'is_owner': true,
      },
      '/channels' => [
        for (final c in channels)
          {'id': c.id, 'name': c.name, 'kind': c.kind, 'created_at': 0},
      ],
      '/members' || '/users' => [
        {'id': me, 'username': 'me', 'display_name': 'Me', 'created_at': 0},
      ],
      '/space/alerts' => {'alerts': <Object>[]},
      '/space/rules' => <String, Object>{},
      '/space/setup' => {
        'claimed_by_me': false,
        'completed': true,
        'capacity': <String, Object>{},
      },
      '/discord-import' || '/slack-import' => {'names_shown': true},
      '/space/dock/slots/badges' => {'badges': <String, Object>{}},
      '/auth/ws-ticket' => {'ticket': 'tix', 'expires_at': 0},
      '/sync' => {'scopes': <Object>[]},
      '/voice/transcription-notice' => {
        'mode': 'on_request',
        'acknowledged': true,
      },
      _ => const <Object>[],
    };
  }

  List<Object> _participants(String channelId) => [
    for (final id in inCall[channelId] ?? const <String>[])
      {'user_id': id, 'display_name': id},
  ];

  static http.Response _json(int status, Object body) => http.Response(
    jsonEncode(body),
    status,
    headers: {'content-type': 'application/json'},
  );
}

const _everything = (1 << 40) - 1;

class _WakeUpApi extends api.SlimmApi {
  _WakeUpApi(this._server, api.SessionStore session)
    : super(
        baseUrl: Uri.parse('http://localhost:8080'),
        session: session,
        httpClient: MockClient(_server._answer),
      );

  final WakeUpServer _server;

  @override
  WebSocketChannel openWebSocket(Uri url) {
    final socket = WakeUpSocket(_server.latency);
    _server.sockets.add(socket);
    return socket;
  }
}

/// One accepted socket: it answers the hello and each ping until it [dies].
class WakeUpSocket implements WebSocketChannel {
  WakeUpSocket(this._latency);

  final Duration _latency;
  final _down = StreamController<dynamic>();
  bool _dead = false;

  /// Closes from the other end, as the system does to a sleeping app's socket.
  void ends() => unawaited(_down.close());

  /// Goes mute without closing, as a socket the phone's system ended in its sleep.
  void dies() => _dead = true;

  void push(Map<String, Object?> frame) => _down.add(jsonEncode(frame));

  void _heard(dynamic raw) {
    if (_dead) return;
    final frame = jsonDecode(raw as String) as Map<String, dynamic>;
    final answer = switch (frame['type']) {
      'hello' => {'type': 'hello', 'protocol': api.protocolVersion},
      'ping' => {'type': 'pong'},
      _ => null,
    };
    if (answer == null) return;
    Timer(_latency, () {
      if (!_down.isClosed) push(answer);
    });
  }

  @override
  Stream<dynamic> get stream => _down.stream;

  @override
  late final WebSocketSink sink = _Sink(this);

  @override
  Future<void> get ready => Future<void>.delayed(_latency);

  @override
  int? get closeCode => null;

  @override
  String? get closeReason => null;

  @override
  String? get protocol => null;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Sink implements WebSocketSink {
  _Sink(this._socket);

  final WakeUpSocket _socket;
  final _done = Completer<void>();

  @override
  void add(dynamic data) => _socket._heard(data);

  @override
  void addError(Object error, [StackTrace? stackTrace]) {}

  @override
  Future<void> addStream(Stream<dynamic> stream) => stream.forEach(add);

  @override
  Future<void> close([int? closeCode, String? closeReason]) async {
    if (!_done.isCompleted) _done.complete();
    if (!_socket._down.isClosed) unawaited(_socket._down.close());
  }

  @override
  Future<void> get done => _done.future;
}
