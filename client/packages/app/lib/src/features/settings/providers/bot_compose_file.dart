// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The compose file that runs a ready-made bot, with its address and token filled in.
library;

import 'dart:convert';

import 'ready_bots.dart';

const botComposeFileName = 'compose.yaml';

/// [server] as a program is given it, without a slash at the end.
String botAddress(Uri server) =>
    server.toString().replaceFirst(RegExp(r'/+$'), '');

/// Where a container on any machine reaches [server], or null where none can:
/// the bot library sends its token over https only, and localhost is the container itself.
String? botHostAddress(Uri server) =>
    server.isScheme('https') && !isThisMachine(server)
    ? botAddress(server)
    : null;

/// JSON leaves these as they are, and YAML allows them only as an escape.
final _unprintable = RegExp('[\u007f-\u009f\u2028\u2029\ufeff]');

/// [value] as a quoted YAML string that compose takes literally: it would read `$` as a variable.
String _quoted(String value) =>
    jsonEncode(value.replaceAll(r'$', r'$$')).replaceAllMapped(
      _unprintable,
      (m) => '\\u${m[0]!.codeUnitAt(0).toRadixString(16).padLeft(4, '0')}',
    );

/// The service `docs/bots/adding-a-bot.md` describes.
String botComposeFile({
  required ReadyBot bot,
  required String address,
  required String token,
  required Map<String, String> settings,
}) {
  final id = bot.id;
  final given = [
    for (final s in bot.settings) ...[
      '\n      ${s.name}: ${_quoted(settings[s.name] ?? '')}',
      if (s.isHttp(settings[s.name] ?? '')) '\n      ${s.allowHttp}: "1"',
    ],
  ].join();
  return '''
services:
  $id:
    image: ${bot.image}
    restart: unless-stopped
    environment:
      SLIMM_URL: ${_quoted(address)}
      SLIMM_BOT_TOKEN: ${_quoted(token)}$given
    volumes: ["$id:/data"]
    read_only: true
    tmpfs: ["/tmp"]
    cap_drop: [ALL]
    security_opt: ["no-new-privileges:true"]
volumes:
  $id:
''';
}
