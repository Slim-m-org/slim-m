// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The call history carries how far the device clock is from the server's, read
/// from the reply's `Date` header, so a wrong device clock cannot distort it.
library;

import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:slimm_api/api.dart';
import 'package:test/test.dart';

const _days = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
const _months = [
  'Jan',
  'Feb',
  'Mar',
  'Apr',
  'May',
  'Jun',
  'Jul',
  'Aug',
  'Sep',
  'Oct',
  'Nov',
  'Dec',
];

String _httpDate(DateTime at) {
  final u = at.toUtc();
  String two(int n) => n.toString().padLeft(2, '0');
  return '${_days[u.weekday - 1]}, ${two(u.day)} ${_months[u.month - 1]} '
      '${u.year} ${two(u.hour)}:${two(u.minute)}:${two(u.second)} GMT';
}

SlimmApi _api(Map<String, String> headers) => SlimmApi(
      baseUrl: Uri.parse('http://localhost:8080'),
      session: SessionStore(
        tokens: const TokenPair(
          userId: 'u1',
          accessToken: 'a',
          refreshToken: 'r',
          accessExpiresAt: 0,
        ),
      ),
      httpClient: MockClient(
        (request) async => http.Response(
          jsonEncode({
            'retention_days': 30,
            'canvas_object_count': 0,
            'calls': <Object>[]
          }),
          200,
          headers: {'content-type': 'application/json', ...headers},
        ),
      ),
    );

void main() {
  test('a server 3 hours ahead of the device reads as +3 hours', () async {
    final ahead = DateTime.now().add(const Duration(hours: 3));
    final history = await _api({'date': _httpDate(ahead)}).listVoiceCalls('c');
    expect(
      history.serverClockOffsetMs,
      closeTo(const Duration(hours: 3).inMilliseconds, 3000),
    );
    expect(
      history.serverNow(1000),
      closeTo(1000 + const Duration(hours: 3).inMilliseconds, 3000),
    );
  });

  test('no Date header leaves the device clock as it is', () async {
    final history = await _api(const {}).listVoiceCalls('c');
    expect(history.serverClockOffsetMs, 0);
    expect(history.serverNow(1000), 1000);
  });

  test('an unreadable Date header is ignored', () async {
    final history = await _api({'date': 'yesterday-ish'}).listVoiceCalls('c');
    expect(history.serverClockOffsetMs, 0);
  });
}
