// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// This device's own conversation with the media server for direct play: can
/// it be reached, who is the viewer there, and can they see the title.
///
/// The bot never hands out a credential (decision 0050 section 4 kept the
/// admin key on the bot host), so the viewer signs in with their own account
/// and the token stays on this device. See
/// docs/decisions/0050-watch-party-sync-authority-and-direct-play.md.
library;

import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:slimm_api/api.dart' show AppLog, LogTag;

/// Thrown when the media server turns down a sign-in.
class JellyfinSignInRefused implements Exception {
  const JellyfinSignInRefused();
}

/// Thrown when the media server no longer accepts the stored token.
class JellyfinUnauthorized implements Exception {
  const JellyfinUnauthorized();
}

class JellyfinSession {
  const JellyfinSession({required this.token, required this.userId});

  final String token;
  final String userId;
}

class JellyfinDirectClient {
  JellyfinDirectClient(this._http, {required this.deviceId});

  final http.Client _http;
  final String deviceId;

  static const Duration _timeout = Duration(seconds: 4);

  String _auth([String? token]) =>
      'MediaBrowser ${token == null ? '' : 'Token="$token", '}'
      'Client="slim-m", Device="slim-m", DeviceId="$deviceId", Version="1"';

  static const int _maxRedirects = 3;

  /// A GET that follows a redirect only within the server it was sent to.
  Future<http.Response> _get(
    Uri uri, {
    Map<String, String> headers = const {},
  }) async {
    var at = uri;
    for (var hop = 0; ; hop++) {
      final request = http.Request('GET', at)
        ..followRedirects = false
        ..headers.addAll(headers);
      final response = await http.Response.fromStream(
        await _http.send(request),
      );
      final location = response.headers['location'];
      if (response.statusCode < 300 ||
          response.statusCode >= 400 ||
          location == null ||
          hop == _maxRedirects) {
        return response;
      }
      final next = at.resolve(location);
      if (!_sameServer(at, next)) return response;
      at = next;
    }
  }

  /// The same host and port, or that host's move from http to https.
  static bool _sameServer(Uri from, Uri to) =>
      from.host == to.host &&
      (from.origin == to.origin ||
          (from.scheme == 'http' &&
              to.scheme == 'https' &&
              from.port == 80 &&
              to.port == 443));

  /// Whether the media server answers at [baseUrl] from this device.
  Future<bool> reachable(String baseUrl) async {
    try {
      final response = await _get(
        Uri.parse('$baseUrl/System/Info/Public'),
      ).timeout(_timeout);
      return response.statusCode == 200;
    } on Object catch (error, stack) {
      AppLog.swallowed(
        LogTag.voice,
        'The media server did not answer; treated as unreachable',
        error,
        stack,
      );
      return false;
    }
  }

  Future<JellyfinSession> signIn(
    String baseUrl, {
    required String username,
    required String password,
  }) async {
    // A password is never re-sent wherever a redirect points.
    final request =
        http.Request('POST', Uri.parse('$baseUrl/Users/AuthenticateByName'))
          ..followRedirects = false
          ..headers.addAll({
            'authorization': _auth(),
            'content-type': 'application/json',
          })
          ..bodyBytes = utf8.encode(
            jsonEncode({'Username': username, 'Pw': password}),
          );
    final response = await _http
        .send(request)
        .then(http.Response.fromStream)
        .timeout(_timeout);
    if (response.statusCode == 401 || response.statusCode == 400) {
      throw const JellyfinSignInRefused();
    }
    if (response.statusCode != 200) {
      throw http.ClientException(
        'The media server answered ${response.statusCode}',
      );
    }
    final json = jsonDecode(response.body) as Map<String, dynamic>;
    return JellyfinSession(
      token: json['AccessToken'] as String,
      userId: (json['User'] as Map<String, dynamic>)['Id'] as String,
    );
  }

  /// Whether the signed-in account's library holds [itemId]; false on a 404, [JellyfinUnauthorized] on a 401, an error otherwise.
  Future<bool> canSee(
    String baseUrl,
    JellyfinSession session,
    String itemId,
  ) async {
    final response = await _get(
      Uri.parse('$baseUrl/Users/${session.userId}/Items/$itemId'),
      headers: {'authorization': _auth(session.token)},
    ).timeout(_timeout);
    if (response.statusCode == 200) return true;
    if (response.statusCode == 404) return false;
    if (response.statusCode == 401) throw const JellyfinUnauthorized();
    throw http.ClientException(
      'The media server answered ${response.statusCode}',
    );
  }

  /// The original file, untranscoded, and the header that authorises it.
  ({String url, Map<String, String> headers}) original(
    String baseUrl,
    JellyfinSession session,
    String itemId,
  ) => (
    url: '$baseUrl/Videos/$itemId/stream?static=true',
    headers: {'authorization': _auth(session.token)},
  );
}
