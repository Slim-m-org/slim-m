// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The busiest settings panes keep their section headers few: voice groups its
/// controls into four cards (a fifth for the overlay where it exists), appearance's display controls into one.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:slimm_app/src/features/voice/screens/voice_settings_screen.dart';
import 'package:slimm_app/src/features/settings/widgets/appearance_settings_section.dart';
import 'package:slimm_app/src/features/settings/widgets/display_settings_page.dart';
import 'package:slimm_app/src/features/settings/widgets/settings_section_header.dart';

import '../voice/voice_settings_screen_harness.dart';

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets('the voice pane has four section headers', (tester) async {
    await tester.pumpWidget(
      wrap(const VoiceSettingsBody(), overrides: ungatedSession()),
    );
    await tester.pumpAndSettle();

    expect(find.byType(SettingsSectionHeader), findsNWidgets(4));
    expect(find.text('Video'), findsOneWidget);
  });

  testWidgets('the appearance pane sits under one section header', (
    tester,
  ) async {
    await tester.pumpWidget(wrap(const AppearanceSettingsSection()));
    await tester.pumpAndSettle();

    expect(find.byType(SettingsSectionHeader), findsOneWidget);
    expect(find.text('Text and layout'), findsOneWidget);
    expect(find.text('Badges in member list'), findsNothing);
    expect(find.byKey(DisplaySettingsPage.spacingSliderKey), findsNothing);
    expect(
      find.byKey(AppearanceSettingsSection.scaleSliderKey),
      findsOneWidget,
    );
  });
}
