// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Gates every public `SlimmApi` method against something in the app calling
/// it, so a wired endpoint with no way to reach it fails here instead of
/// shipping.
///
/// This project has paid for that exact shape three times. `Routes.settings`
/// was registered, built and tested with nothing navigating to it, which left
/// sign-out, the device list and account deletion unreachable through a whole
/// release. `markRead` had no call site, so every channel stayed lit as
/// unread. `report` and `blockUser` had an endpoint, a wire model and an admin
/// triage screen, and no caller anywhere.
///
/// Neither existing gate can see it. `route_reachability_test.dart` reads
/// route constants out of `routes.dart` only, and `schema_coverage_test.dart`
/// compares the schema against this package's own `_send` call sites - it
/// proves the client *can* call a route, never that anything does.
///
/// The allowlist below is the point rather than an escape hatch: an entry has
/// to say why, and it fails in both directions. An allowlisted method that
/// gains a caller fails as a stale entry, and one naming a method that no
/// longer exists fails too, so a rename cannot quietly retire an exemption.
/// That is the shape `crates/slimm-server/tests/response_contract`'s
/// `UNCOVERED` already uses on the server side.
///
/// `_concatDart` runs every file through `codeOnly` (`slimm_test_support`) before
/// `_mentions` ever searches it: reproduced directly, replacing a method's
/// only real call with a trailing `// used to call kickVoiceParticipant
/// here` comment on that same line passed this gate before that existed.
library;

import 'dart:io';

import 'package:test/test.dart';

import 'package:slimm_test_support/source_gates.dart';

const _importScreens = 'the screens for copying a Discord server are the '
    'next step of docs/discord-compat (2026-12-22)';

/// Methods with no caller in `packages/app/lib`, and why that is not drift.
///
/// Each of these is a real gap rather than a decision, except the first. They
/// are listed so the gap is visible and counted, not so it is forgiven.
const Map<String, String> _allowlist = {
  'getDiscordImport': _importScreens,
  'beginDiscordImport': _importScreens,
  'cancelDiscordImport': _importScreens,
  'renewDiscordImportCode': _importScreens,
  'listDiscordImportChannels': _importScreens,
  'startDiscordImport': _importScreens,
  'pauseDiscordImport': _importScreens,
  'setDiscordImportNames': _importScreens,
  'answerDiscordImportGone': _importScreens,
  'eraseDiscordImportPerson': _importScreens,
  'issueDiscordClaimCode': _importScreens,
  'lookUpDiscordClaim': _importScreens,
  'claimDiscordPerson': _importScreens,
  'removeDiscordImport': _importScreens,
  'clearReactions': 'moderation bots take reactions off a message; the app has '
      'no control for it yet (2026-12-22)',
  'canvasObjectsById': 'reads by id for HTTP-only agents; the app holds the '
      'region it paints and follows the op stream (2026-11-27)',
  'canvasObject': 'one object by id for HTTP-only agents; the app already '
      'holds every object it draws (2026-11-27)',
  'canvasBoardSummary':
      'board count and bounds for HTTP-only agents looking for '
          'empty space; the app paints from the viewport (2026-11-27)',
  'holdCanvasCursor': 'a held cursor for HTTP-only agents; the app draws its '
      'own pointer over the socket (2026-12-01)',
  'clearCanvasCursor': 'the other half of holdCanvasCursor, with the same '
      'API-client-only audience (2026-12-01)',
  'renderCanvas':
      'a picture of a board region for HTTP-only agents that cannot '
          'see it; the app paints the board itself (2026-12-01)',
  'placeCanvasObjects': 'the batch place for bots that draw hundreds of marks; '
      'the app commits one gesture at a time through placeCanvasObject '
      '(2026-11-03)',
  'renameCustomEmoji': 'bots rename emoji through the Discord-shaped API; the '
      'emoji settings offer add and remove only so far (2026-12-22)',
  'endPoll': 'bots end their own polls through the Discord-shaped API; the '
      'app only shows that a poll ended so far (2026-12-22)',
  'heartbeatPresence': 'REST-only presence for bots and agents: the app holds '
      'a WebSocket, which is its presence (2026-11-27)',
  'endPresenceHeartbeat': 'the other half of heartbeatPresence, with the same '
      'API-client-only audience (2026-11-27)',
  'getExport': 'one export by id, for API clients and scripts that follow a '
      'single job; the app holds at most one job per kind and polls the short '
      'list from listExports instead (2026-10-20)',
  'getBotCommands': 'a bot\'s own registration was only read by the commands '
      'section of its profile card, which the owner asked to remove '
      '(2026-10-18). The route and binding stay: it is the documented wire '
      'contract for third-party clients',
  'memberPermissions': 'bot accounts only: the server answers 403 to a '
      'person, so the app has no use for it (2026-10-18)',
  'ownPermissions': 'for REST-only clients that cannot decode the bitmask; the '
      'app reads the bitmask from Me and the channel route (2026-11-27)',
  'getMember': 'the member-route alias of getUser, for REST-only clients; the '
      'app resolves profiles through getUser (2026-11-27)',
  'fetchDataKeyStatus':
      'the confirm screen for the data key export is a client '
          'follow-up; the server side shipped first (2026-12-03)',
  'confirmDataKeyExport': 'the other half of fetchDataKeyStatus, with the same '
      'follow-up (2026-12-03)',
  'getConnectorSelf': 'a connector\'s own token only: the server answers '
      '403 to a person, so the app has no use for it (2026-11-22)',
  'answerConnectorRun': 'a connector\'s own token only: it answers runs '
      'the server forwards to it, which a person never receives (2026-11-22)',
  'bulkDeleteMessagesByAuthor': 'the author-plus-window sibling of '
      'bulkDeleteMessages: the server route and its index exist so a raid '
      'response is not "select 64 ids by hand", but no transcript UI offers '
      '"delete this author\'s recent messages" as a single action yet. Same '
      'shape bulkDeleteMessages itself carried in this allowlist until MOD13 '
      'built the multi-select that finally called it',
  'createPrivateThread':
      'bots run the thread through the Discord-shaped API; the app has '
          'no way to start one yet (2026-12-22)',
  'setThreadLock':
      'bots run the thread through the Discord-shaped API; the app has '
          'no thread members or lock control yet (2026-12-22)',
  'listThreadMembers':
      'bots run the thread through the Discord-shaped API; the app has '
          'no thread members or lock control yet (2026-12-22)',
  'addThreadMember':
      'bots run the thread through the Discord-shaped API; the app has '
          'no thread members or lock control yet (2026-12-22)',
  'removeThreadMember':
      'bots run the thread through the Discord-shaped API; the app has '
          'no thread members or lock control yet (2026-12-22)',
  'uploadAttachmentStream': 'the single-request half of '
      'uploadAttachmentAuto, which is what the composer calls: it picks this '
      'for small files and for servers without upload sessions, so the app '
      'reaches it only through that method (2026-10-15)',
};

/// Names that are not API surface, so their absence proves nothing.
const Set<String> _notApiSurface = {'close', 'dispose', 'clear'};

void main() {
  final repoRoot = findRepoRoot();
  final apiSrc = Directory('${repoRoot.path}/client/packages/api/lib/src');
  final appLib = Directory('${repoRoot.path}/client/packages/app/lib');

  final declared = _publicSlimmApiMethods(apiSrc);
  final appSource = _concatDart(appLib);

  /// Guards the two scans themselves. Both assertions below are "this name
  /// does not appear", which a scanner returning nothing would satisfy for
  /// every name at once.
  test('both sides of the comparison actually parsed', () {
    expect(
      declared.length,
      greaterThan(60),
      reason: 'only ${declared.length} SlimmApi methods parsed; the extractor '
          'has probably stopped matching a declaration shape',
    );
    for (final known in ['sendMessage', 'listChannels', 'login', 'sync']) {
      expect(
        declared.keys,
        contains(known),
        reason: '$known is unmistakably a SlimmApi method and was not found',
      );
    }
    expect(appSource.length, greaterThan(100000));
    expect(appSource, contains('sendMessage'));
  });

  test('every public SlimmApi method has a caller in the app', () {
    final unreachable = <String>[];
    for (final entry in declared.entries) {
      if (_allowlist.containsKey(entry.key)) continue;
      if (_notApiSurface.contains(entry.key)) continue;
      if (!_mentions(appSource, entry.key)) {
        unreachable.add('${entry.key} (${entry.value})');
      }
    }
    expect(
      unreachable,
      isEmpty,
      reason:
          'these SlimmApi methods have no caller under packages/app/lib, so '
          'whatever they do cannot be reached by anyone using the app:\n'
          '  ${unreachable.join('\n  ')}\n'
          'Either wire one up, or add it to _allowlist in this file with the '
          'reason it is deliberately unreachable.',
    );
  });

  test('no allowlist entry has quietly become reachable', () {
    final stale =
        _allowlist.keys.where((m) => _mentions(appSource, m)).toList();
    expect(
      stale,
      isEmpty,
      reason: 'these are allowlisted as unreachable and now have a caller: '
          '${stale.join(', ')}. Delete their entries; an exemption that is no '
          'longer true is how the next real gap gets hidden.',
    );
  });

  test('no allowlist entry names a method that no longer exists', () {
    final unknown =
        _allowlist.keys.where((m) => !declared.containsKey(m)).toList();
    expect(
      unknown,
      isEmpty,
      reason: 'these are allowlisted but are not SlimmApi methods: '
          '${unknown.join(', ')}. A rename or a deletion left the entry '
          'behind, and a stale exemption silently covers whatever takes the '
          'old name next.',
    );
  });
}

/// Whether [source] uses [name] as an identifier rather than as a substring
/// of a longer one, so `report` does not match `reportPushLifecycle`.
bool _mentions(String source, String name) =>
    RegExp('(?<![A-Za-z0-9_])${RegExp.escape(name)}(?![A-Za-z0-9_])')
        .hasMatch(source);

/// Public method names declared on `SlimmApi` itself or on one of the
/// extensions in its `part` files, mapped to the file declaring each.
///
/// Scoped by walking the top-level declarations rather than matching every
/// indented method in the package: `models.dart` and `events.dart` have their
/// own `toJson`, `parse` and `close`, none of which is API surface.
/// Shared plumbing the endpoint libraries call, public only so they can see it across files.
const _transportHelpers = {'sendStreamed', 'openDownload', 'retryDirectRoute'};

Map<String, String> _publicSlimmApiMethods(Directory apiSrc) {
  final onSlimmApi = RegExp(r'^(class SlimmApi\b|extension \w+ on SlimmApi\b)');
  final topLevel = RegExp(r'^(class |extension |mixin |enum )');
  final declaration = RegExp(
    r'^  (?!return\b|await\b|final\b|const\b|var\b|if\b|for\b)'
    r'[A-Za-z_][\w<>,\s?\[\]]*?\s+([a-z][A-Za-z0-9_]*)\s*\(',
  );

  final found = <String, String>{};
  for (final file in apiSrc.listSync().whereType<File>()) {
    if (!file.path.endsWith('.dart')) continue;
    final text = file.readAsStringSync();
    final fileName = file.uri.pathSegments.last;
    if (!fileName.startsWith('client') || fileName == 'client_transport.dart') {
      continue;
    }
    var inside = false;
    for (final line in text.split('\n')) {
      if (onSlimmApi.hasMatch(line)) {
        inside = true;
        continue;
      }
      if (topLevel.hasMatch(line)) {
        inside = false;
        continue;
      }
      if (!inside) continue;
      final match = declaration.firstMatch(line);
      final name = match?.group(1);
      if (name != null &&
          !name.startsWith('_') &&
          !_transportHelpers.contains(name)) {
        found[name] = file.uri.pathSegments.last;
      }
    }
  }
  return found;
}

String _concatDart(Directory dir) => dir
    .listSync(recursive: true)
    .whereType<File>()
    .where((f) => f.path.endsWith('.dart'))
    .map((f) => codeOnly(f.readAsStringSync()))
    .join('\n');
