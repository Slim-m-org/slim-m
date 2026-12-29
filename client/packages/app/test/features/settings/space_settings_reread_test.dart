// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What a row, a form and a list do when a re-read is slow, failing or repeated.
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/settings/providers/join_gate_providers.dart';
import 'package:slimm_app/src/features/settings/widgets/join_gate_section.dart';
import 'package:slimm_app/src/features/settings/widgets/totp_policy_row.dart';
import 'package:slimm_app/src/features/settings/widgets/trial_accounts_row.dart';
import 'package:slimm_app/src/features/settings/widgets/welcome_section.dart';
import 'package:slimm_app/src/providers/live_events.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_app/src/sync/providers/sync_status.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_platform/testing.dart';

import '../../support/fake_api.dart';

http.Response _json(Object body, [int status = 200]) => http.Response(
  jsonEncode(body),
  status,
  headers: {'content-type': 'application/json'},
);

class World {
  bool trial = false;
  int reads = 0;
  int writes = 0;
  bool failReads = false;
  Completer<void>? holdRead;
  Completer<void>? holdWrite;
  final events = StreamController<api.ServerEvent>.broadcast(sync: true);
  late final ProviderContainer container;

  Map<String, Object?> body() => {
    'join_policy': 'invite',
    'totp_policy': 'optional',
    'trial_accounts': trial,
    'welcome_enabled': false,
    'welcome_message': '',
    'welcome_default_message': 'hi',
  };

  Future<http.Response> answer(http.Request r) async {
    if (r.url.path == '/space/join-gate') {
      return failReads
          ? _json({'error': 'x', 'message': 'down'}, 503)
          : _json({'enabled': false, 'rules': '', 'joins_paused': false});
    }
    if (r.url.path != '/space/settings') return _json({}, 404);
    if (r.method == 'GET') {
      reads++;
      final now = body();
      if (holdRead case final h?) await h.future;
      if (failReads) return _json({'error': 'x', 'message': 'down'}, 503);
      return _json(now);
    }
    writes++;
    if (holdWrite case final h?) await h.future;
    trial = (jsonDecode(r.body) as Map)['trial_accounts'] as bool? ?? trial;
    return _json(body());
  }
}

Future<World> _pump(WidgetTester tester, List<Widget> rows) async {
  final w = World();
  final c = ProviderContainer(
    overrides: [
      keyStoreProvider.overrideWithValue(InMemoryKeyStore()),
      liveEventsProvider.overrideWithValue(w.events.stream),
      sessionProvider.overrideWithValue(
        api.SessionStore(
          tokens: const api.TokenPair(
            userId: 'admin',
            accessToken: 'a',
            refreshToken: 'r',
            accessExpiresAt: 0,
          ),
        ),
      ),
      mockApiOverride(w.answer),
    ],
  );
  addTearDown(c.dispose);
  w.container = c;
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: c,
      child: MaterialApp(
        theme: buildTheme(Brightness.dark, AppTokens.dark),
        home: Scaffold(body: ListView(children: rows)),
      ),
    ),
  );
  await _frames(tester);
  return w;
}

Future<void> _frames(WidgetTester tester) async {
  for (var i = 0; i < 8; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

bool _shown(WidgetTester tester) => tester
    .widget<AppToggle>(
      find.byWidgetPredicate(
        (w) => w is AppToggle && w.semanticLabel == trialAccountsLabel,
      ),
    )
    .value;

Finder get _toggle => find.byWidgetPredicate(
  (w) => w is AppToggle && w.semanticLabel == trialAccountsLabel,
);

void main() {
  testWidgets('a press back before the reread lands is saved', (tester) async {
    final w = await _pump(tester, const [TrialAccountsRow()]);
    w.holdRead = Completer();
    await tester.tap(_toggle);
    await _frames(tester);
    expect((w.writes, _shown(tester)), (1, true));
    await tester.tap(_toggle);
    await _frames(tester);
    expect((w.writes, _shown(tester)), (2, false));
    w.holdRead!.complete();
    await _frames(tester);
  });

  testWidgets('a press back after a failed reread is saved', (tester) async {
    final w = await _pump(tester, const [TrialAccountsRow()]);
    w.failReads = true;
    await tester.tap(_toggle);
    await _frames(tester);
    expect((w.writes, _shown(tester)), (1, true));
    await tester.tap(_toggle);
    await _frames(tester);
    expect((w.writes, _shown(tester), w.trial), (2, false, false));
  });

  testWidgets('an event read during the save does not flip it back', (
    tester,
  ) async {
    final w = await _pump(tester, const [TrialAccountsRow(), TotpPolicyRow()]);
    w.holdWrite = Completer();
    await tester.tap(_toggle);
    await _frames(tester);
    expect(_shown(tester), true);
    w.events.add(const api.SpaceSettingsChanged());
    await _frames(tester);
    final during = _shown(tester);
    w.holdWrite!.complete();
    await _frames(tester);
    expect((during, _shown(tester)), (true, true));
  });

  testWidgets('flipped back by an event, saved, reread fails', (tester) async {
    final w = await _pump(tester, const [TrialAccountsRow()]);
    w.holdWrite = Completer();
    await tester.tap(_toggle);
    await _frames(tester);
    w.events.add(const api.SpaceSettingsChanged());
    await _frames(tester);
    w.failReads = true;
    w.holdWrite!.complete();
    await _frames(tester);
    expect((_shown(tester), w.trial), (true, true));
  });

  testWidgets('a half typed welcome message survives a failed reread', (
    tester,
  ) async {
    final w = await _pump(tester, const [WelcomeSection()]);
    await tester.enterText(
      find.byWidgetPredicate(
        (w) => w is AppInput && w.semanticLabel == 'Welcome message',
      ),
      'half typed',
    );
    await tester.pump();
    w.failReads = true;
    w.container.read(syncResyncProvider.notifier).state++;
    await _frames(tester);
    final gone = find.text('half typed').evaluate().isEmpty;
    w.failReads = false;
    w.container.read(syncResyncProvider.notifier).state++;
    await _frames(tester);
    final after = find.text('half typed').evaluate().isEmpty;
    expect((gone, after), (false, false));
  });

  testWidgets('half typed rules survive a failed reread', (tester) async {
    final w = await _pump(tester, const [JoinGateSection()]);
    await tester.enterText(
      find.byWidgetPredicate(
        (w) => w is AppInput && w.semanticLabel == 'Rules',
      ),
      'half typed',
    );
    w.failReads = true;
    w.container.invalidate(joinGateProvider);
    await _frames(tester);
    expect(find.text('half typed'), findsOneWidget);
  });

  testWidgets('a burst of events during a read costs one more read', (
    tester,
  ) async {
    final w = await _pump(tester, const [TrialAccountsRow(), TotpPolicyRow()]);
    final before = w.reads;
    w.holdRead = Completer();
    for (var i = 0; i < 10; i++) {
      w.events.add(const api.SpaceSettingsChanged());
      await tester.pump(const Duration(milliseconds: 20));
    }
    w.container.read(syncResyncProvider.notifier).state++;
    await _frames(tester);
    expect(w.reads - before, 1);
    w.holdRead!.complete();
    w.holdRead = null;
    await _frames(tester);
    expect(w.reads - before, 2);
  });
}
