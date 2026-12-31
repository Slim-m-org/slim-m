// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Gates schema/openapi.yaml against the routes SlimmApi actually calls.
///
/// The mirror image of crates/slimm-server/tests/it_infra/openapi_contract.rs on this
/// side of the wire. That test reads the router's real source rather than
/// trusting a hand-maintained list, because a list that only stays accurate
/// if someone remembers to update it always rots; this file does the same
/// for the client, which is exactly how it drifted to documenting roughly
/// twice as many routes as it called in the first place.
///
/// Both sides of the comparison are extracted from source text, not from a
/// generic parser:
///
/// - The schema side is a line-based reader tuned to this file's consistent
///   2-space indent, the same approach and the same trade-off the Rust
///   extractor makes (see its module doc for why: a full YAML parser would
///   also have to resolve `$ref`, which the OpenAPI structure itself does not
///   need for a route-surface comparison).
/// - The client side scans every `.dart` file under lib/src for
///   `_send('METHOD', '/path...')` call sites. It cannot see calls that build
///   their path from anything other than a literal (there are none today),
///   which is why it self-checks: the number of call sites that look
///   literal-led must equal the number that fully parse, so a call shape this
///   scanner cannot handle fails the test instead of silently disappearing
///   from the comparison.
///
/// Each file is run through `stripComments` from `slimm_test_support`
/// before either regex ever sees it - blanking comments but, unlike that
/// file's own `codeOnly`, leaving string content alone, since the path
/// literal itself is what this file needs back out. Reproduced directly
/// before that existed: a `// used to call _send('GET',
/// '/space/analytics') here` comment satisfied both the literal-led and
/// full-parse regex just as completely as the real call it replaced would
/// have, so the self-check saw nothing wrong either.
library;

import 'dart:io';

import 'package:test/test.dart';

import 'package:slimm_test_support/source_gates.dart';

import 'support/send_calls.dart';

/// Routes reachable through something other than `_send`, so their absence
/// from the scanned call set is not drift. Each key is `METHOD /normalized/path`.
const Map<String, String> _allowlist = {
  'DELETE /host/ask': 'ends the link early; the app leaves it to end by itself '
      'after its seven days',
  'POST /hosted/sync': 'the host of a hosted Space says how its sync stands; '
      'no app calls it',
  'PUT /discord-link/options': 'whether bans on Discord are followed; the app '
      'has no control for it yet',
  'DELETE /discord-link/aside/{}': 'gives up one message that did not reach '
      'Discord; the app does not list them yet',
  'GET /healthz': 'an operator liveness probe for the load balancer, never '
      'called by this client: onboarding probes /version instead',
  'GET /ws': 'an HTTP upgrade opened by web_socket_channel in events.dart, '
      'not a request/response call _send could make',
  'GET /web-apps/socket': 'opened by the web app page itself with its '
      'one-use ticket; the client only passes the address on (decision 0149)',
  'GET /web-apps/{}/{}': 'the page a web view or an iframe loads by address, '
      'never a request this client makes (decision 0149)',
  'GET /metrics': 'reads Prometheus text through SlimmApi._fetchBytes, not '
      '_send, the same shape as the byte-fetching routes below: the admin '
      'metrics screen fetches and parses it, but a text scrape is never '
      'JSON, so it needs no JSON-decode attempt to fail on',
  'GET /space/server-logs': 'streams plain text, read through '
      'SlimmApi._fetchBytes like GET /metrics, so there is no _send call to '
      'match',
  'GET /attachments/{}': 'reads raw bytes through SlimmApi._fetchBytes, not '
      '_send: a response that is never JSON needs no JSON decode attempt to '
      'fail on',
  'PUT /attachments/uploads/{}': 'sends a raw body through '
      'SlimmApi._sendStreamed, the same as POST /attachments does for '
      'uploadAttachmentStream, so there is no _send call to match',
  'PUT /slack-import/file': 'sends a part of an export as a raw body, the '
      'same shape as PUT /attachments/uploads/{}',
  'GET /diagnostics/download': 'streams raw filler bytes through the '
      'connection test\'s probe on a pinned client, to time the transfer, so '
      'there is no _send call to match',
  'POST /diagnostics/upload': 'sends a raw generated body through the '
      'connection test\'s probe on a pinned client, the same shape as PUT '
      '/attachments/uploads/{}',
  'GET /channels/{}/canvas/render': 'reads a picture as raw bytes through '
      'SlimmApi._fetchBytes, the same as GET /attachments/{}',
  'GET /users/{}/avatar': 'reads raw bytes through SlimmApi._fetchBytes, the '
      'same as GET /attachments/{}',
  'GET /users/{}/banner': 'reads raw bytes through SlimmApi._fetchBytes, the '
      'same as GET /users/{}/avatar',
  'GET /users/{}/call-tile-picture': 'reads raw bytes through '
      'SlimmApi._fetchBytes, the same as GET /users/{}/avatar',
  'GET /users/{}/links/discord/avatar': 'reads raw bytes through '
      'SlimmApi._fetchBytes, the same as GET /users/{}/avatar',
  'GET /exports/{}/download': 'streams the archive through '
      'SlimmApi._openDownload with no body deadline, the same as '
      'openAttachmentDownload, so there is no _send call to match',
  'GET /downloads/{}': 'opened by the browser itself from the link '
      'createDownloadLink minted, so the client never calls it',
  'GET /space/banner': 'reads raw bytes through SlimmApi._fetchBytes, the '
      'same as GET /attachments/{}',
  'GET /invites/{}/banner': 'an unauthenticated picture read as raw bytes '
      'through SlimmApi.fetchPublicBytes, under a byte cap, so there is no '
      '_send call to match',
  'GET /space/icon': 'reads raw bytes through SlimmApi._fetchBytes, the '
      'same as GET /attachments/{}',
  'GET /invites/{}/icon': 'an unauthenticated picture read as raw bytes '
      'through SlimmApi.fetchPublicBytes, under a byte cap, so there is no '
      '_send call to match',
  'GET /get/{}': 'a redirect a browser follows, opened by address like '
      '/invite/{code}, never fetched by the client',
  'GET /': 'an HTML page a browser loads from the bare address, never this '
      'client',
  'GET /invite/{}': 'an HTML page a browser loads from a shared https link, '
      'never this client',
  'GET /links/steam/callback': 'where Steam sends the member\'s browser '
      'back; the browser loads it, never this client',
  'GET /links/portal/callback':
      'where a sign-in portal sends the member\'s browser back, never a call '
          'this client makes',
  'POST /links/portal/callback':
      'the form a sign-in portal has the member\'s browser send, never a call '
          'this client makes',
  'GET /links/slack/callback': 'where Slack sends the member\'s browser '
      'back; the browser loads it, never this client',
  'GET /links/discord/callback': 'where Discord sends the member\'s browser '
      'back; the browser loads it, never this client',
  'GET /emoji/{}/image': 'reads raw bytes through SlimmApi._fetchBytes, the '
      'same as GET /attachments/{}',
  'GET /soundboard/{}/audio': 'reads raw bytes through SlimmApi._fetchBytes, '
      'the same as GET /attachments/{}',
  'GET /space/themes/{}/picture': 'reads raw bytes through '
      'SlimmApi._fetchBytes, the same as GET /attachments/{}',
  'GET /gifs/preview/{}': 'reads raw bytes through SlimmApi._fetchBytes, the '
      'same as GET /attachments/{}',
  'GET /favorites/{}/preview': 'reads raw bytes through SlimmApi._fetchBytes, '
      'the same as GET /gifs/preview/{}',
  'GET /link-preview/image/{}': 'reads raw bytes through '
      'SlimmApi._fetchBytes, the same as GET /attachments/{}',
  'POST /webhooks/{}/{}': 'unauthenticated delivery for a webhook credential '
      'pasted into somebody else\'s program, never sent by this client - see '
      'docs/decisions/0030-incoming-webhooks.md, which calls out that this '
      'route has no client binding by design',
  'PUT /bots/commands': 'a bot registers its own commands directly over '
      'HTTP from its own process, never from this client - the same shape '
      'as POST /webhooks/{}/{} above. See '
      'docs/decisions/0031-bot-command-registration.md',
  'PUT /bots/ui': 'a bot registers its own menu entries and call controls '
      'from its process, never from this client - the same shape as PUT '
      '/bots/commands above. See docs/decisions/0045-bot-contributed-ui.md',
  'PUT /channels/{}/watch-session': 'the bot running a watch party states '
      'its session from its own process, never from this client, which only '
      'reads it - the same shape as PUT /bots/ui above. See '
      'docs/decisions/0050-watch-party-sync-authority-and-direct-play.md',
  'DELETE /channels/{}/watch-session': 'the bot ends its own session, the '
      'same shape as PUT /channels/{}/watch-session above',
  'POST /channels/{}/watch-session/tick': 'the bot re-samples its session '
      'every 5 seconds, the same shape as PUT /channels/{}/watch-session '
      'above; this client receives the watch.tick frame instead',
  'POST /channels/{}/ephemeral-messages': 'a bot answers a member privately '
      'from its own process, never from this client, which only receives the '
      'message.ephemeral frame - the same shape as PUT /bots/commands above. '
      'See docs/decisions/0037-ephemeral-bot-messages.md',
  'PUT /channels/{}/ephemeral-messages/{}': 'a bot changes its own private '
      'answer from its process; this client only receives another '
      'message.ephemeral frame, the same shape as the POST above',
  'PUT /channels/{}/messages/{}/components': 'a bot replaces its own '
      'buttons from its process; this client only receives the '
      'message.components frame. See '
      'docs/decisions/0039-bot-message-buttons.md',
  'POST /channels/{}/interactions/{}/ack': 'a bot acknowledges a press from '
      'its own process; this client only receives interaction.answered. See '
      'docs/decisions/0039-bot-message-buttons.md',
  'POST /channels/{}/interactions/{}/form': 'a bot opens a form for a press '
      'from its own process; this client only receives interaction.form. See '
      'docs/decisions/0083-bot-token-reissue-select-menus-and-forms.md',
  'POST /voice/webhook': 'called only by the configured LiveKit deployment '
      'itself, verified by its own JWT signature rather than a session - '
      'the same "no client binding by design" shape as POST /webhooks/{}/{} '
      'above. See docs/decisions/0032-voice-participant-webhooks.md',
  'GET /hosted/move': 'for whoever hosts the server, '
      'who shows a key of their own; no client has it. See '
      'docs/discord-compat/hosted-move.md',
  'POST /hosted/move': 'for whoever hosts the server, '
      'who shows a key of their own; no client has it. See '
      'docs/discord-compat/hosted-move.md',
  'DELETE /hosted/move': 'for whoever hosts the server, '
      'who shows a key of their own; no client has it. See '
      'docs/discord-compat/hosted-move.md',
  'POST /hosted/move/pause': 'for whoever hosts the server, '
      'who shows a key of their own; no client has it. See '
      'docs/discord-compat/hosted-move.md',
  'POST /hosted/move/invite': 'for whoever hosts the server, '
      'who shows a key of their own; no client has it. See '
      'docs/discord-compat/hosted-move.md',
  'POST /hosted/owner-reset': 'for whoever hosts the server, '
      'who shows a key of their own; no client has it. See '
      'docs/discord-compat/hosted-move.md',
  'POST /hosted/second-step-off': 'for whoever hosts the server, '
      'who shows a key of their own; no client has it. See '
      'docs/discord-compat/hosted-move.md',
  'GET /channels/{}/pins/count': 'the pins sheet shows no count, so the '
      'client binding was removed as dead; the server route stays',
  'PUT /channels/{}/overwrites/{}/{}': 'the permissions grid always saves '
      'through the batch route, so the single-target binding was removed as '
      'dead; the server route stays',
};

const _httpMethods = {
  'get',
  'post',
  'put',
  'patch',
  'delete',
  'head',
  'options',
  'trace',
};

void main() {
  final repoRoot = findRepoRoot();
  final schemaFile = File('${repoRoot.path}/schema/openapi.yaml');
  final clientSrcDir = Directory(
    '${repoRoot.path}/client/packages/api/lib/src',
  );

  test('the schema and client route extractors both find something', () {
    // A gate that can silently see zero routes on either side would pass
    // forever without checking anything; fail loudly instead.
    expect(_extractSchemaRoutes(schemaFile), isNotEmpty);
    expect(_extractClientRouteKeys(clientSrcDir), isNotEmpty);
  });

  test('the allowlist only names routes the schema actually documents', () {
    // Guards against a stale entry surviving a route rename or removal, which
    // would otherwise quietly widen the gate for nothing.
    final schemaKeys =
        _extractSchemaRoutes(schemaFile).map((r) => r.key).toSet();
    for (final key in _allowlist.keys) {
      expect(
        schemaKeys,
        contains(key),
        reason: '$key is allowlisted but not documented in schema/openapi.yaml',
      );
    }
  });

  test(
      'every documented route has a matching SlimmApi call, or a reasoned '
      'allowlist entry', () {
    final schemaRoutes = _extractSchemaRoutes(schemaFile);
    final clientKeys = _extractClientRouteKeys(clientSrcDir);

    final missing = <String>[];
    for (final route in schemaRoutes) {
      if (clientKeys.contains(route.key)) continue;
      if (_allowlist.containsKey(route.key)) continue;
      missing.add(
        '${route.key} (schema/openapi.yaml:${route.line}) has no matching '
        '_send call anywhere under client/packages/api/lib/src, and no '
        'allowlist entry',
      );
    }
    missing.sort();

    expect(
      missing,
      isEmpty,
      reason: '\nclient/packages/api has drifted from schema/openapi.yaml:\n\n'
          '${missing.join('\n')}\n',
    );
  });
}

// --- Locating the repo ---

// --- Schema-side extraction ---

class _SchemaRoute {
  const _SchemaRoute(this.method, this.path, this.line);

  final String method;
  final String path;
  final int line;

  String get key => '$method $path';
}

/// Extracts every `(method, path)` documented under `paths:` in
/// schema/openapi.yaml. A path key sits at exactly two spaces of indent
/// (`  /channels:`) and an HTTP-method key for it sits at exactly four
/// (`    get:`), sibling to things like `parameters:` that are skipped
/// because they are not one of the known verbs.
List<_SchemaRoute> _extractSchemaRoutes(File schemaFile) {
  final lines = schemaFile.readAsLinesSync();
  final routes = <_SchemaRoute>[];
  var inPaths = false;
  String? currentPath;

  for (var i = 0; i < lines.length; i++) {
    final rawLine = lines[i];
    final lineNo = i + 1;

    if (rawLine == 'paths:') {
      inPaths = true;
      continue;
    }
    if (!inPaths) continue;
    if (rawLine.trim().isEmpty) continue;
    // A line back at column 0 (`components:`) ends the `paths:` block.
    if (!rawLine.startsWith(' ')) break;

    final indent = rawLine.length - rawLine.trimLeft().length;
    final trimmed = rawLine.trim();

    if (indent == 2 && trimmed.startsWith('/') && trimmed.endsWith(':')) {
      currentPath = trimmed.substring(0, trimmed.length - 1);
      continue;
    }

    if (indent == 4 && trimmed.endsWith(':')) {
      final key = trimmed.substring(0, trimmed.length - 1);
      if (key.isNotEmpty && !key.contains(' ') && _httpMethods.contains(key)) {
        final path = currentPath;
        if (path == null) {
          fail(
            'schema/openapi.yaml:$lineNo: found method `$key:` with no '
            'enclosing path key above it',
          );
        }
        routes.add(_SchemaRoute(key.toUpperCase(), _normalize(path), lineNo));
      }
    }
  }

  return routes;
}

// --- Client-side extraction ---

/// Matches a call site whose first argument is a string literal, e.g.
/// `_send('GET', ...`. Deliberately narrower than matching `_send(` alone: it
/// must exclude the method's own declaration (`Future<Object?> _send(` is
/// followed by a type, not a quote) and its recursive retry call (followed by
/// the bare `method` identifier, not a quote), neither of which is a route.
final RegExp _literalLedCall = RegExp(r"\bsend\(\s*'");

/// The same call site, fully parsed into its method and path literals.
final RegExp _fullCall = RegExp(r"\bsend\(\s*'([A-Z]+)'\s*,\s*'([^']*)'");

/// Scans every `.dart` file directly under [srcDir] for `_send(...)` call
/// sites and returns the normalized `METHOD /path` key for each.
///
/// Self-checks per file: every call site this function's own literal-led
/// detector *finds* must also be fully *parsed*, or it fails loudly rather
/// than quietly returning a partial (and therefore falsely narrow) route set.
Set<String> _extractClientRouteKeys(Directory srcDir) {
  final keys = <String>{};

  final files = srcDir
      .listSync()
      .whereType<File>()
      .where((f) => f.path.endsWith('.dart'))
      .toList();
  expect(
    files,
    isNotEmpty,
    reason: 'found no .dart files under ${srcDir.path}; route discovery '
        'itself is broken, not the client having no source',
  );

  for (final file in files) {
    final text = inlinePathConstants(stripComments(file.readAsStringSync()));
    final literalLedCount = _literalLedCall.allMatches(text).length;
    final parsed = _fullCall.allMatches(text).toList();

    expect(
      parsed.length,
      literalLedCount,
      reason: '${file.path}: found $literalLedCount call site(s) shaped like '
          "_send('...', but only parsed ${parsed.length} into a method and "
          'a path literal; fix _fullCall in schema_coverage_test.dart before '
          'trusting this gate',
    );

    for (final match in parsed) {
      final method = match.group(1)!;
      final path = match.group(2)!;
      keys.add('$method ${_placeholderInterpolations(path)}');
    }
  }

  return keys;
}

/// Replaces a Dart string-interpolation path segment (`$channelId`,
/// `${kind.wire}`) with the same `{}` placeholder [_normalize] turns a
/// schema `{channelId}` segment into, so the two sides compare equal despite
/// spelling "one path parameter here" completely differently.
String _placeholderInterpolations(String path) => path
    .split('/')
    .map((segment) => segment.contains('\$') ? '{}' : segment)
    .join('/');

// --- Shared normalization ---

/// Turns a schema `{channelId}`-style segment into the same `{}` placeholder
/// [_placeholderInterpolations] produces for the client side. Every other
/// segment, and the number and order of segments, is compared literally, so a
/// genuinely different path still fails.
String _normalize(String path) => path
    .split('/')
    .map(
      (segment) => segment.startsWith('{') &&
              segment.endsWith('}') &&
              segment.length >= 2
          ? '{}'
          : segment,
    )
    .join('/');
