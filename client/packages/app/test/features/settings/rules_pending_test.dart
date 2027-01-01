// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A person who still has the rules to accept is told so where they are
/// looking, and a read that failed is asked again by itself.
library;

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:slimm_app/src/features/settings/widgets/rules_gate_banner_host.dart';
import 'package:slimm_app/src/permissions.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../channel_history_harness.dart';

const _bar = 'Accept the rules to start chatting.';
const _banner = 'Read and accept the rules to join the conversation.';
const _readOnly = 'You cannot send messages here.';

http.Response _json(Object body, [int status = 200]) => http.Response(
  jsonEncode(body),
  status,
  headers: {'content-type': 'application/json'},
);

class _Gate {
  bool pending = true;

  /// How many reads of the rules fail before one answers.
  int failures = 0;
  int reads = 0;

  Future<http.Response?> answer(http.Request request) async {
    switch ((request.method, request.url.path)) {
      case ('GET', '/space/rules'):
        reads++;
        if (failures > 0) {
          failures--;
          return _json({'error': 'down'}, 500);
        }
        return _json({
          'rules': 'Be kind.',
          'rules_channel_id': 'c1',
          'pending': pending,
        });
      case ('POST', '/space/rules/accept'):
        pending = false;
        return http.Response('', 204);
      case ('GET', '/channels/c1/permissions'):
        return _json({
          'permissions': pending
              ? Perm.viewChannel
              : Perm.viewChannel | Perm.sendMessages,
        });
    }
    return null;
  }
}

Future<void> _mount(WidgetTester tester, _Gate gate) async {
  await mountChannel(
    tester,
    serverSeqs: const [1],
    seededSeqs: const [1],
    answerFirst: gate.answer,
    around: (screen) => RulesGateBannerHost(child: screen),
  );
}

Future<void> _done(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await flush(tester);
}

void main() {
  testWidgets('the composer bar offers the rules, and replaces the banner', (
    tester,
  ) async {
    await _mount(tester, _Gate());

    expect(find.text(_bar), findsOneWidget);
    expect(find.text('Read the rules'), findsOneWidget);
    expect(find.text(_banner), findsNothing);
    expect(find.text(_readOnly), findsNothing);
    await _done(tester);
  });

  testWidgets('the shield sits level with the button on one row', (
    tester,
  ) async {
    await _mount(tester, _Gate());
    tester.view.physicalSize = const Size(1200, 700);
    await flush(tester);

    expect(
      tester.getCenter(find.byIcon(AppIcons.shield)).dy,
      closeTo(tester.getCenter(find.text('Read the rules')).dy, 1),
    );
    await _done(tester);
  });

  testWidgets('accepting from the bar brings the composer back', (
    tester,
  ) async {
    await _mount(tester, _Gate());

    await tester.tap(find.text('Read the rules'));
    await flush(tester);
    await tester.tap(find.text('I accept the rules'));
    await flush(tester);

    expect(find.text(_bar), findsNothing);
    expect(find.text(_banner), findsNothing);
    expect(find.text(_readOnly), findsNothing);
    await _done(tester);
  });

  testWidgets('a rules read that keeps failing is asked again by itself', (
    tester,
  ) async {
    final gate = _Gate()..failures = 3;
    await _mount(tester, gate);

    for (final seconds in [2, 5, 15]) {
      await tester.pump(Duration(seconds: seconds));
      await flush(tester);
    }

    expect(gate.reads, 4);
    expect(find.text(_bar), findsOneWidget);
    await _done(tester);
  });

  for (final width in const [320.0, 390.0]) {
    testWidgets('the bar fits a ${width.round()} px phone at text scale 2', (
      tester,
    ) async {
      tester.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await _mount(tester, _Gate());
      tester.view.physicalSize = Size(width, 700);
      await flush(tester);

      final button = tester.getRect(find.text('Read the rules'));
      expect(button.left, greaterThanOrEqualTo(0));
      expect(button.right, lessThanOrEqualTo(width));
      expect(button.bottom, lessThanOrEqualTo(700));
      await _done(tester);
    });
  }
}
