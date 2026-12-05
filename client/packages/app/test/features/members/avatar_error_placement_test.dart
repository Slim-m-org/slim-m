// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A failed picture change reports under the Picture row, not at the foot of
/// the Identity card where a 1280x800 settings dialog scrolls it out of sight.
library;

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:slimm_api/api.dart';
import 'package:slimm_app/src/features/members/widgets/avatar_settings_section.dart';
import 'package:slimm_app/src/features/messages/widgets/system_photo_picker.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_platform/testing.dart';

import '../../support/fake_api.dart';
import '../composer/composer_harness.dart' show usePicker;

void main() {
  testWidgets(
    'the picture error sits right under the Picture row at 1280x800',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      usePicker(null, failure: PlatformException(code: 'no_portal'));

      final container = ProviderContainer(
        overrides: [
          systemPhotoPickerAvailableProvider.overrideWithValue(false),
          keyStoreProvider.overrideWithValue(InMemoryKeyStore()),
          sessionProvider.overrideWithValue(
            SessionStore(
              tokens: const TokenPair(
                userId: 'self',
                accessToken: 'access',
                refreshToken: 'refresh',
                accessExpiresAt: 0,
              ),
            ),
          ),
          mockApiOverride((request) async {
            if (request.url.path == '/me') {
              return http.Response(
                jsonEncode({
                  'id': 'self',
                  'username': 'self',
                  'display_name': 'Self',
                  'created_at': 0,
                  'permissions': 0,
                }),
                200,
                headers: {'content-type': 'application/json'},
              );
            }
            return http.Response('', 404);
          }),
        ],
      );
      addTearDown(container.dispose);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: buildTheme(Brightness.light, AppTokens.light),
            home: const Scaffold(
              body: SingleChildScrollView(child: AvatarSettingsSection()),
            ),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 200));

      await tester.tap(find.text('Change').first);
      await tester.pump(const Duration(milliseconds: 400));
      await tester.tap(find.text('Choose photo'));
      await tester.pump(const Duration(milliseconds: 400));

      final error = find.textContaining('Could not open the file picker');
      expect(error, findsOneWidget);
      final errorTop = tester.getTopLeft(error).dy;
      final pictureBottom = tester
          .getBottomLeft(find.text('Square images work best.'))
          .dy;
      final displayNameTop = tester.getTopLeft(find.text('Display name')).dy;
      expect(errorTop, greaterThan(pictureBottom));
      expect(errorTop, lessThan(displayNameTop));
    },
  );
}
