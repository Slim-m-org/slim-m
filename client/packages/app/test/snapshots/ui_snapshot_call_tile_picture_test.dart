// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// "Your tile in calls" standing on a picture of its own, and the frame that
/// picture is cropped in, at phone and desktop size in both themes. PNGs are
/// written only under SLIMM_UI_SNAPSHOTS=1.
library;

import 'dart:async';
import 'dart:io';

import 'package:flutter/painting.dart' show Color;
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/members/providers/banner_bytes.dart';
import 'package:slimm_app/src/features/members/providers/member_actions.dart';
import 'package:slimm_app/src/features/messages/widgets/system_photo_picker.dart';
import 'package:slimm_app/src/features/voice/providers/voice_controller.dart';
import 'package:slimm_app/src/providers/providers.dart';

import '../features/composer/composer_harness.dart'
    show FakePlatformFile, usePicker;
import '../features/screen_overlay/animated_gif.dart';
import '../features/voice/voice_snapshot_fixtures.dart'
    show SnapshotVoiceController;
import '../ui_snapshot_support.dart';

/// One of the app's own free theme pictures.
final _photo = File('assets/themes/sundown/picture.webp').readAsBytesSync();

api.Me _me({required bool pictured}) => api.Me(
  id: 'user-nick',
  username: 'nick',
  displayName: 'Nick',
  createdAt: 1790000000000,
  permissions: 0,
  profileColor: 0,
  avatarUpdatedAt: 1,
  bannerUpdatedAt: 1,
  callTile: pictured ? api.CallTileGround.picture : api.CallTileGround.banner,
  callTilePictureUpdatedAt: pictured ? 1 : null,
  keepsCallTilePicture: true,
);

/// An upload that is still on its way, or is turned away.
class _Uploads extends MemberActions {
  _Uploads(super.api, {required this.refused});

  final bool refused;

  @override
  Future<api.UserProfile> uploadCallTilePicture(
    List<int> bytes, {
    String? botId,
  }) async {
    if (refused) throw const api.ForbiddenException('no');
    return Completer<api.UserProfile>().future;
  }
}

/// Decoding is engine work the test's fake clock never completes.
Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 8; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 100)),
    );
    await tester.pump(const Duration(milliseconds: 100));
  }
}

void main() {
  setUpAll(loadRealFonts);

  final gif = animatedGif(const [Color(0xFF4A6B7C), Color(0xFF4A6B7C)]);

  for (final viewport in phoneAndDesktop) {
    for (final refused in const [false, true]) {
      final what = refused ? 'refused' : 'saving';
      testWidgets('call tile picture $what at $viewport', (tester) async {
        usePicker(FakePlatformFile('a.gif', gif));
        await renderSurface(
          tester,
          '/settings',
          viewport,
          'dark',
          'call-tile-picture-$what-$viewport-dark',
          knownTransient: true,
          overrides: [
            systemPhotoPickerAvailableProvider.overrideWithValue(false),
            voiceControllerProvider.overrideWith(
              (ref) => SnapshotVoiceController(ref, const VoiceState()),
            ),
            meProvider.overrideWith((ref) async => _me(pictured: false)),
            bannerBytesProvider.overrideWith((ref, key) async => _photo),
            memberActionsProvider.overrideWith(
              (ref) => _Uploads(ref.watch(apiProvider), refused: refused),
            ),
          ],
          afterSettle: (tester) async {
            await tester.tap(find.text('Profile').first);
            await _settle(tester);
            await tester.ensureVisible(find.text('Your tile in calls'));
            await _settle(tester);
            await tester.runAsync(() => tester.tap(find.text('A picture')));
            await _settle(tester);
            expect(
              find.textContaining(
                refused ? 'Could not upload' : 'Saving your picture.',
              ),
              findsOne,
            );
          },
        );
      });
    }
    for (final theme in const ['dark', 'light']) {
      for (final cropping in const [false, true]) {
        final what = cropping ? 'crop' : 'row';
        testWidgets('call tile picture $what at $viewport ($theme)', (
          tester,
        ) async {
          usePicker(FakePlatformFile('sundown.webp', _photo));
          await renderSurface(
            tester,
            '/settings',
            viewport,
            theme,
            'call-tile-picture-$what-$viewport-$theme',
            overrides: [
              systemPhotoPickerAvailableProvider.overrideWithValue(false),
              voiceControllerProvider.overrideWith(
                (ref) => SnapshotVoiceController(ref, const VoiceState()),
              ),
              meProvider.overrideWith((ref) async => _me(pictured: !cropping)),
              bannerBytesProvider.overrideWith((ref, key) async => _photo),
              callTilePictureBytesProvider.overrideWith(
                (ref, key) async => _photo,
              ),
            ],
            afterSettle: (tester) async {
              await tester.tap(find.text('Profile').first);
              await _settle(tester);
              await tester.ensureVisible(find.text('Your tile in calls'));
              await _settle(tester);
              if (!cropping) return;
              await tester.runAsync(() => tester.tap(find.text('A picture')));
              await _settle(tester);
              expect(find.text('Use picture'), findsOne);
            },
          );
        });
      }
    }
  }
}
