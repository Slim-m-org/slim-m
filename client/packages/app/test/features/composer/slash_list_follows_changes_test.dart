// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The composer's list of module commands follows a role change and a
/// reconnect, or a command somebody may now use is posted as plain text.
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/providers/admin_providers.dart';
import 'package:slimm_app/src/providers/live_events.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_test_support/slimm_test_support.dart';

import 'composer_harness.dart';

const _roll = {
  'module_id': 'dice',
  'command': 'roll',
  'name': 'roll',
  'description': 'Roll',
};

final _refProvider = Provider<Ref>((ref) => ref);

class _Rig {
  final controller = TextEditingController();
  final sends = Sends();
  final events = StreamController<api.ServerEvent>.broadcast();

  /// What this member may run now, as the server would list it.
  bool allowed = false;
  int runs = 0;

  Future<void> pump(WidgetTester tester) async {
    SharedPreferences.setMockInitialValues({});
    await tester.pumpWidget(
      composerHarness(
        controller: controller,
        sends: sends,
        platform: TargetPlatform.linux,
        extraOverrides: [liveEventsProvider.overrideWithValue(events.stream)],
        apiBuilder: (ref) => testApi((request) async {
          final path = request.url.path;
          if (request.method == 'POST' &&
              path == '/modules/dice/commands/roll') {
            runs++;
            return _json({'ok': true, 'message_id': 'm1'});
          }
          if (path == '/modules/slash-commands') {
            return _json([if (allowed) _roll]);
          }
          return http.Response('{}', 404);
        }, session: ref.watch(sessionProvider)),
      ),
    );
    await _frames(tester);
    // The signed-in shell keeps this one alive for the session.
    _container(tester).listen(roleChangeWatcherProvider, (_, _) {});
    await _frames(tester);
  }

  ProviderContainer _container(WidgetTester tester) =>
      ProviderScope.containerOf(tester.element(_field));

  Finder get _field => find.byWidgetPredicate(
    (w) => w is EditableText && w.controller == controller,
  );

  Future<void> roll(WidgetTester tester) async {
    await tester.enterText(_field, '/roll 2d6');
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await _frames(tester);
  }

  Future<void> close(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await _frames(tester);
    controller.dispose();
    await events.close();
  }
}

http.Response _json(Object body) => http.Response(
  jsonEncode(body),
  200,
  headers: {'content-type': 'application/json'},
);

Future<void> _frames(WidgetTester tester) async {
  for (var i = 0; i < 5; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

void main() {
  testWidgets('control: a command known from the start runs', (tester) async {
    final rig = _Rig()..allowed = true;
    await rig.pump(tester);
    await rig.roll(tester);
    final (runs, posts) = (rig.runs, rig.sends.count);
    await rig.close(tester);
    expect((runs, posts), (1, 0));
  });

  testWidgets('a role that allows it now is followed at once', (tester) async {
    final rig = _Rig();
    await rig.pump(tester);
    rig.allowed = true;
    // What the server publishes when a role gets a module's right.
    rig.events.add(const api.RoleChanged(roleId: 'members'));
    await _frames(tester);
    await rig.roll(tester);
    final (runs, posts) = (rig.runs, rig.sends.count);
    await rig.close(tester);
    expect((runs, posts), (1, 0), reason: 'posted as text for all to read');
  });

  testWidgets('a module installed or switched is followed at once', (
    tester,
  ) async {
    final rig = _Rig();
    await rig.pump(tester);
    rig.allowed = true;
    rig.events.add(const api.SpaceSettingsChanged());
    await _frames(tester);
    await rig.roll(tester);
    final (runs, posts) = (rig.runs, rig.sends.count);
    await rig.close(tester);
    expect((runs, posts), (1, 0), reason: 'posted as text for all to read');
  });

  testWidgets('a reconnect reads the list again', (tester) async {
    final rig = _Rig();
    await rig.pump(tester);
    rig.allowed = true;
    refreshPermissionsAfterReconnect(rig._container(tester).read(_refProvider));
    await _frames(tester);
    await rig.roll(tester);
    final (runs, posts) = (rig.runs, rig.sends.count);
    await rig.close(tester);
    expect((runs, posts), (1, 0), reason: 'posted as text for all to read');
  });
}
