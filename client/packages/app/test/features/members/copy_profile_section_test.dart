// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Settings > Profile's "Copy from another Space".
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_api/api.dart';
import 'package:slimm_app/src/features/members/providers/profile_copy_controller.dart';
import 'package:slimm_app/src/features/members/widgets/copy_profile_section.dart';
import 'package:slimm_app/src/features/members/widgets/profile_fields_section.dart';
import 'package:slimm_app/src/providers/server_info.dart';
import 'package:slimm_design_system/design_system.dart';

import 'profile_copy_rig.dart';

Future<ProviderContainer> _open(
  WidgetTester tester,
  ProfileServer here,
  List<ProfileServer> others,
) async {
  final sources = [
    for (final other in others)
      other.source('https://${other.userId}.example', [
        serverInfoProvider.overrideWith(
          (ref) async => Version(
            name: 'slim-m',
            version: '1',
            protocol: 1,
            spaceName: '${other.userId} place',
          ),
        ),
      ]),
  ];
  final container = await signedInTo(
    here,
    overrides: [profileSourcesProvider.overrideWith((ref) => sources)],
  );
  tester.view.physicalSize = const Size(390, 1600);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        theme: buildTheme(Brightness.light, AppTokens.light),
        home: const Scaffold(
          body: SingleChildScrollView(
            child: Column(
              children: [ProfileFieldsSection(), CopyProfileSection()],
            ),
          ),
        ),
      ),
    ),
  );
  await _settle(tester);
  return container;
}

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 6; i++) {
    await tester.runAsync(() => pumpEventQueue(times: 50));
    await tester.pump(const Duration(milliseconds: 150));
  }
}

Finder _button(String label) => find.widgetWithText(AppButton, label);

void main() {
  testWidgets('the profile is shown before anything is replaced', (
    tester,
  ) async {
    final here = ProfileServer('new', {'about': 'written here'});
    await _open(tester, here, [ProfileServer.full()]);
    await tester.tap(_button('Copy'));
    await _settle(tester);
    expect(find.text('Copy your profile from ann place?'), findsOneWidget);
    expect(find.text('Ann of Maps'), findsOneWidget);
    expect(here.writes, isEmpty);

    await tester.tap(_button('Copy').last);
    await _settle(tester);
    expect(find.text('Copy your profile from ann place?'), findsNothing);
    expect(here.pictures['banner'], animatedBanner);
    expect(find.text(longAbout), findsOneWidget, reason: 'the field follows');
  });

  testWidgets('what did not come over is named and tried again', (
    tester,
  ) async {
    final here = ProfileServer('new')..refuses.add('/me/banner');
    await _open(tester, here, [ProfileServer.full()]);
    await tester.tap(_button('Copy'));
    await _settle(tester);
    await tester.tap(_button('Copy').last);
    await _settle(tester);
    expect(find.text('Your banner could not be copied.'), findsOneWidget);
    await tester.tapAt(const Offset(10, 10));
    await _settle(tester);

    expect(find.text('Your banner could not be copied'), findsOneWidget);
    await tester.tap(_button('Try again'));
    await _settle(tester);
    expect(find.text('This Space still refused it.'), findsOneWidget);

    here.refuses.clear();
    await tester.tap(_button('Try again'));
    await _settle(tester);
    expect(here.pictures['banner'], animatedBanner);
    expect(find.text('Your banner could not be copied'), findsNothing);
  });

  testWidgets('a Space that does not answer copies nothing', (tester) async {
    final here = ProfileServer('new');
    final away = ProfileServer.full()..refuses.add('/me');
    await _open(tester, here, [away]);
    await tester.tap(_button('Copy'));
    await _settle(tester);
    expect(find.text('Could not read your profile there.'), findsOneWidget);
    await tester.tap(_button('Copy').last, warnIfMissed: false);
    await _settle(tester);
    expect(here.writes, isEmpty);
  });

  testWidgets('with no other Space there is no such section', (tester) async {
    await _open(tester, ProfileServer('new'), const []);
    expect(find.text(CopyProfileSection.title), findsNothing);
  });

  testWidgets('a text being typed is not replaced under the cursor', (
    tester,
  ) async {
    final here = ProfileServer('new', {'about': 'written here'});
    final container = await _open(tester, here, [ProfileServer.full()]);
    await tester.enterText(find.text('written here'), 'half a sen');
    await tester.pump();
    final source = container.read(profileSourcesProvider).single;
    unawaited(
      source.read().then(
        (profile) =>
            container.read(profileCopyProvider.notifier).copy(source, profile),
      ),
    );
    await _settle(tester);
    expect(here.me['about'], longAbout);
    expect(find.text('half a sen'), findsOneWidget);
  });
}
