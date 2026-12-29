// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A gone account is "Deleted user"; one not answered yet must not read so.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/members/providers/person_name.dart';
import 'package:slimm_app/src/features/members/providers/user_profiles.dart';

const _dana = api.UserProfile(
  id: 'u1',
  username: 'dana',
  displayName: 'Dana',
  createdAt: 0,
);

Future<String> _watched(
  WidgetTester tester,
  Future<api.UserProfile?> answer,
) async {
  var name = '';
  await tester.pumpWidget(
    ProviderScope(
      overrides: [userProfileProvider.overrideWith((ref, id) => answer)],
      child: Consumer(
        builder: (context, ref, _) {
          name = watchPersonName(ref, 'u1');
          return const SizedBox();
        },
      ),
    ),
  );
  await tester.pump();
  return name;
}

void main() {
  test('no id, or a lookup that answered nobody, is a deleted user', () {
    expect(personName(null, (present: false, profile: null)), 'Deleted user');
    expect(
      personName('u1', (present: true, profile: null), cached: 'Old Name'),
      'Deleted user',
    );
  });

  test('one not asked about yet keeps what is known, else Someone', () {
    const unasked = (present: false, profile: null);
    expect(personName('u1', unasked, cached: 'Old Name'), 'Old Name');
    expect(personName('u1', unasked), 'Someone');
    expect(personName('u1', (present: true, profile: _dana)), 'Dana');
  });

  testWidgets('a lookup still under way does not read as deleted', (
    tester,
  ) async {
    expect(
      await _watched(tester, Completer<api.UserProfile?>().future),
      'Someone',
    );
  });

  testWidgets('a lookup that found nobody reads as deleted', (tester) async {
    expect(await _watched(tester, Future.value()), 'Deleted user');
  });

  testWidgets('a lookup that failed does not read as deleted', (tester) async {
    final failed = Future<api.UserProfile?>.error(Exception('offline'))
      ..ignore();
    expect(await _watched(tester, failed), 'Someone');
  });
}
