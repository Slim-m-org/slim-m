// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The real shell with many direct messages, for the rail's tests: who is
/// there, who is calling, and the rows and headings to ask about.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/main.dart' show appChromeBuilder;
import 'package:slimm_app/src/features/channels/providers/dm_list.dart';
import 'package:slimm_app/src/features/channels/widgets/channel_rail.dart';
import 'package:slimm_app/src/providers/live_events.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_data/data.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_test_support/slimm_test_support.dart';

import '../ui_snapshot_support.dart';

/// How many conversations [pumpDmShell] holds unless told otherwise.
const dmCount = 100;

/// The rail's rows by default: the newest, which here is the highest number.
const newestDm = dmCount - 1;

String dmName(int i) => 'Person ${i.toString().padLeft(3, '0')}';

final dmLive = StreamController<api.ServerEvent>.broadcast();

Finder dmRow(int i) => find.byKey(ValueKey('dm-$i')).first;

/// The ids whose call roster was asked for.
final dmAsked = <String>{};

/// The conversation somebody else is calling in, if any.
String? dmCalling;

Future<http.Response> _respond(http.Request request) async {
  final path = request.url.path;
  if (path.endsWith('/voice/roster')) {
    final id = path.split('/').reversed.elementAt(2);
    dmAsked.add(id);
    if (id == dmCalling) {
      return jsonHttpResponse({
        'participants': [
          {
            'user_id': 'peer',
            'identity': 'peer',
            'display_name': 'Peer',
            'joined_at': 0,
            'muted': false,
            'video': false,
            'screen': false,
          },
        ],
      });
    }
  }
  return fixtureResponse(request);
}

Future<({ProviderContainer container, SlimmDatabase db})> pumpDmShell(
  WidgetTester tester, {
  required Size size,
  required String route,
  TextScaler? textScaler,
  int count = dmCount,
  int? shownRows,
}) async {
  dmAsked.clear();
  dmCalling = null;
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final fixture = await fixtureContainer(
    extraOverrides: [
      liveEventsProvider.overrideWithValue(dmLive.stream),
      apiProvider.overrideWith((ref) {
        final client = api.SlimmApi(
          baseUrl: Uri.parse('http://localhost:8080'),
          session: ref.watch(sessionProvider),
          httpClient: MockClient(_respond),
        );
        ref.onDispose(client.close);
        return client;
      }),
    ],
  );
  final store = await fixture.container.read(storeProvider.future);
  // The fixture's own conversation would take one of the eight rows.
  for (final held in await store.allChannels()) {
    if (held.kind == 'dm') await store.removeChannel(held.id);
  }
  if (shownRows != null) {
    await fixture.container
        .read(railDmRowsControllerProvider.notifier)
        .select(shownRows);
  }
  await store.upsertChannels([
    for (var i = 0; i < count; i++)
      api.Channel(
        id: 'dm-$i',
        name: dmName(i),
        kind: 'dm',
        createdAt: 1000 + i,
        dmParticipantId: 'peer-$i',
      ),
  ]);
  final app = MaterialApp.router(
    debugShowCheckedModeBanner: false,
    theme: buildTheme(Brightness.dark, AppTokens.dark),
    routerConfig: fixtureRouter(route),
    builder: appChromeBuilder,
  );
  await tester.pumpWidget(
    RepaintBoundary(
      key: snapshotBoundary,
      child: UncontrolledProviderScope(
        container: fixture.container,
        child: textScaler == null
            ? app
            : MediaQuery(
                data: MediaQueryData(size: size, textScaler: textScaler),
                child: app,
              ),
      ),
    ),
  );
  await dmFrames(tester);
  return fixture;
}

Future<void> dmFrames(WidgetTester tester) async {
  for (var i = 0; i < 4; i++) {
    await tester.pump(const Duration(milliseconds: 350));
  }
}

int builtDmRows([int count = dmCount]) => [
  for (var i = 0; i < count; i++) i,
].where((i) => find.text(dmName(i)).evaluate().isNotEmpty).length;

final drawerHolder = find.byWidgetPredicate(
  (w) => w is Scaffold && w.drawer != null,
);

/// The conversation whose row holds the keyboard, if one does.
int? focusedDmRow() {
  int? row;
  FocusManager.instance.primaryFocus?.context?.visitAncestorElements((a) {
    final key = a.widget.key;
    if (key is! ValueKey<String> || !key.value.startsWith('dm-')) return true;
    row = int.parse(key.value.substring(3));
    return false;
  });
  return row;
}

ScrollPosition railPosition(WidgetTester tester) =>
    Scrollable.of(tester.element(dmRow(newestDm))).position;

/// The "Direct messages" heading's button in the rail.
final dmHeading = find.descendant(
  of: find.byKey(ChannelRail.surfaceKey),
  matching: find.text('Direct messages'),
);

Finder inRail(String text) => find.descendant(
  of: find.byKey(ChannelRail.surfaceKey),
  matching: find.text(text),
);

Future<void> sayInDm(ProviderContainer container, int i) async {
  final store = await container.read(storeProvider.future);
  await store.applyMessage(
    api.Message(
      id: 'said-$i',
      channelId: 'dm-$i',
      authorId: 'peer-$i',
      authorDisplayName: dmName(i),
      seq: 1,
      content: 'hello',
      createdAt: 1000000 + i,
      editedAt: null,
    ),
  );
}
