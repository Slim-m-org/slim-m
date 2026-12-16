// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The address a web app opens at (decision 0149): ticket in the fragment, the
/// socket as a url-encoded ws address, only http(s) servers.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/modules/providers/web_app_url.dart';
import 'package:slimm_app/src/features/modules/providers/web_apps.dart';

const _session = api.WebAppSession(
  pagePath: '/web-apps/arena/abc',
  socketPath: '/web-apps/socket',
  ticket: 'tk-1',
  expiresAtMs: 1,
);

void main() {
  test('the url is the page with ticket, socket and theme in the fragment', () {
    final url = webAppUrl(
      server: Uri.parse('https://slim.example.com'),
      session: _session,
      dark: true,
    )!;
    expect(url.scheme, 'https');
    expect(url.host, 'slim.example.com');
    expect(url.path, '/web-apps/arena/abc');
    expect(url.query, isEmpty);
    expect(
      url.fragment,
      't=tk-1&s=wss%3A%2F%2Fslim.example.com%2Fweb-apps%2Fsocket&theme=dark',
    );
  });

  test('a plain http server keeps its port and gets a ws socket', () {
    final url = webAppUrl(
      server: Uri.parse('http://localhost:8080/'),
      session: _session,
      dark: false,
    )!;
    expect(
      url.toString(),
      startsWith('http://localhost:8080/web-apps/arena/abc#'),
    );
    expect(
      url.fragment,
      contains('s=ws%3A%2F%2Flocalhost%3A8080%2Fweb-apps%2Fsocket'),
    );
    expect(url.fragment, endsWith('theme=light'));
  });

  test('a server under a path prefix keeps the prefix', () {
    final url = webAppUrl(
      server: Uri.parse('https://example.com/slim'),
      session: _session,
      dark: true,
    )!;
    expect(url.path, '/slim/web-apps/arena/abc');
  });

  test('a server that is not http or https opens nothing', () {
    for (final server in ['ftp://example.com', 'file:///tmp', 'javascript:1']) {
      expect(
        webAppUrl(server: Uri.parse(server), session: _session, dark: true),
        isNull,
        reason: server,
      );
    }
  });

  test('a page path that leaves the server opens nothing', () {
    for (final path in [
      '//evil.example/x',
      'https://evil.example/x',
      r'/a\b',
      '',
    ]) {
      final session = api.WebAppSession(
        pagePath: path,
        socketPath: '/web-apps/socket',
        ticket: 't',
        expiresAtMs: 1,
      );
      expect(
        webAppUrl(
          server: Uri.parse('https://slim.example.com'),
          session: session,
          dark: true,
        ),
        isNull,
        reason: path,
      );
    }
  });

  test('a ticket with reserved characters is encoded', () {
    const session = api.WebAppSession(
      pagePath: '/p',
      socketPath: '/s',
      ticket: 'a&b=c',
      expiresAtMs: 1,
    );
    final url = webAppUrl(
      server: Uri.parse('https://x.example'),
      session: session,
      dark: true,
    )!;
    expect(url.fragment, startsWith('t=a%26b%3Dc&'));
  });

  test('playing words', () {
    expect(webAppPlayingWords(0), 'Nobody playing');
    expect(webAppPlayingWords(1), '1 playing');
    expect(webAppPlayingWords(12), '12 playing');
  });

  test('webAppOf finds a module or nothing', () {
    const app = api.WebApp(
      moduleId: 'arena',
      title: 'A',
      maxPlayers: 4,
      playing: 0,
    );
    expect(webAppOf(const [app], 'arena'), app);
    expect(webAppOf(const [app], 'other'), isNull);
  });
}
