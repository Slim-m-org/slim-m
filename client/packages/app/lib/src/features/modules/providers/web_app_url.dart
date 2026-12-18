// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The address a web app's page is opened at (decision 0149). The ticket rides
/// in the fragment, so it reaches no server log; never print the result.
library;

import 'package:slimm_api/api.dart' as api;

/// What a framed page posts to its parent to be closed; a native view hears `window.close()`.
const webAppLeaveMessage = 'slimm:leave';

/// `<server><page_path>#t=<ticket>&s=<ws url>&theme=dark|light`, or null when
/// the server is not http(s) or the session's paths are not paths on it.
Uri? webAppUrl({
  required Uri server,
  required api.WebAppSession session,
  required bool dark,
}) {
  final secure = server.scheme == 'https';
  if (!secure && server.scheme != 'http') return null;
  if (!_isPath(session.pagePath) || !_isPath(session.socketPath)) return null;
  final prefix = server.path.endsWith('/')
      ? server.path.substring(0, server.path.length - 1)
      : server.path;
  final socket = Uri(
    scheme: secure ? 'wss' : 'ws',
    host: server.host,
    port: server.hasPort ? server.port : null,
    path: '$prefix${session.socketPath}',
  );
  final fragment =
      't=${Uri.encodeQueryComponent(session.ticket)}'
      '&s=${Uri.encodeQueryComponent(socket.toString())}'
      '&theme=${dark ? 'dark' : 'light'}';
  return Uri(
    scheme: server.scheme,
    host: server.host,
    port: server.hasPort ? server.port : null,
    path: '$prefix${session.pagePath}',
    fragment: fragment,
  );
}

// A path on the same server: one slash first, never a network-path reference.
bool _isPath(String path) =>
    path.startsWith('/') && !path.startsWith('//') && !path.contains('\\');
