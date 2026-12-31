// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// When the preview of our own share may be drawn, by what is shared and where the app stands.
library;

import 'dart:ui' show Size;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/voice/providers/own_share_preview.dart';
import 'package:slimm_app/src/features/voice/providers/shared_screen_place.dart';
import 'package:slimm_app/src/features/voice/providers/voice_controller.dart';
import 'package:slimm_rtc/rtc.dart';

import '../../support/fake_voice.dart';
import 'voice_controller_harness.dart';

VoiceParticipant _me(ShareSurface surface, {bool sharing = true}) =>
    VoiceParticipant(
      identity: 'me',
      name: 'me',
      isSpeaking: false,
      isMuted: false,
      isLocal: true,
      isScreenSharing: sharing,
      shareSurface: surface,
    );

class _FixedPlace extends SharedScreenPlaceWatch {
  _FixedPlace(this.place);

  final SharedScreenPlace place;

  @override
  SharedScreenPlace build() => place;
}

const _screen = ScreenShareSource(id: '0', name: 'Screen 1');

class _Rig {
  _Rig({
    ShareSurface published = ShareSurface.screen,
    ScreenShareSource? source,
    SharedScreenPlace place = SharedScreenPlace.here,
    ShareHost host = ShareHost.desktop,
    bool listsSources = true,
  }) {
    container = ProviderContainer(
      overrides: [
        shareHostProvider.overrideWithValue(host),
        sharedScreenPlaceProvider.overrideWith(() => _FixedPlace(place)),
        mainWindowSizeProvider.overrideWithValue(() => window),
        voiceControllerProvider.overrideWith(
          (ref) => voice = FakeVoiceController(
            ref,
            session: FakeSession(sourcePickerUseful: listsSources),
            initial: VoiceState(
              channelId: 'c1',
              state: VoiceSessionState.connected,
              screenSharing: true,
              participants: [_me(published)],
            ),
          ),
        ),
      ],
    );
    addTearDown(container.dispose);
    container.read(voiceControllerProvider.notifier).share.lastShareSource =
        source;
    container.listen(ownSharePreviewProvider, (_, _) {});
  }

  Size window = const Size(1920, 1040);
  late final ProviderContainer container;
  late final FakeVoiceController voice;

  OwnSharePreview get preview => container.read(ownSharePreviewProvider);
}

void main() {
  setUp(() {
    localShareSurface.value = null;
    localShareCapturedSize.value = null;
  });
  tearDown(() {
    localShareSurface.value = null;
    localShareCapturedSize.value = null;
  });

  group('a whole screen', () {
    test('with the app on it mirrors, and there is nothing to offer', () {
      expect(_Rig(source: _screen).preview, OwnSharePreview.mirrors);
      localShareSurface.value = ShareSurface.screen;
      expect(_Rig(listsSources: false).preview, OwnSharePreview.mirrors);
      localShareSurface.value = null;
      expect(_Rig(host: ShareHost.phone).preview, OwnSharePreview.mirrors);
    });

    test('with the app on another monitor is previewed', () {
      final rig = _Rig(source: _screen, place: SharedScreenPlace.elsewhere);
      expect(rig.preview, OwnSharePreview.clear);
    });

    test('that nobody can place is offered, and drawn once asked for', () {
      final rig = _Rig(source: _screen, place: SharedScreenPlace.unknown);
      expect(rig.preview, OwnSharePreview.mayMirror);
      rig.container.read(ownShareAnywayProvider.notifier).show();
      expect(rig.preview, OwnSharePreview.anyway);
      rig.container.read(ownShareAnywayProvider.notifier).hide();
      expect(rig.preview, OwnSharePreview.mayMirror);
    });

    test('a choice the portal did not name may be a window', () {
      expect(
        _Rig(source: _screen, listsSources: false).preview,
        OwnSharePreview.mayMirror,
      );
    });
  });

  test('what was asked for is forgotten with the share', () {
    final rig = _Rig(source: _screen, place: SharedScreenPlace.unknown);
    rig.container.read(ownShareAnywayProvider.notifier).show();
    rig.voice.update(
      (s) => s.copyWith(
        screenSharing: false,
        participants: [_me(ShareSurface.screen, sharing: false)],
      ),
    );
    expect(rig.preview, OwnSharePreview.clear);
    rig.voice.update(
      (s) => s.copyWith(
        screenSharing: true,
        participants: [_me(ShareSurface.screen)],
      ),
    );
    expect(rig.preview, OwnSharePreview.mayMirror);
  });

  group('a window the app listed itself', () {
    OwnSharePreview of(ScreenShareSource source) =>
        _Rig(published: ShareSurface.window, source: source).preview;

    test('is previewed, except our own', () {
      expect(
        of(const ScreenShareSource(id: '5', name: 'Terminal', isWindow: true)),
        OwnSharePreview.clear,
      );
      expect(
        of(
          const ScreenShareSource(
            id: '6',
            name: 'slim-m',
            isWindow: true,
            isOwnWindow: true,
          ),
        ),
        OwnSharePreview.mirrors,
      );
      expect(
        of(const ScreenShareSource(id: '6', name: 'slim-m', isWindow: true)),
        OwnSharePreview.mayMirror,
      );
    });

    test('an application is previewed', () {
      expect(
        _Rig(published: ShareSurface.application).preview,
        OwnSharePreview.clear,
      );
    });
  });

  group('a window picked in the portal', () {
    _Rig share(({int width, int height})? size) {
      localShareSurface.value = ShareSurface.window;
      localShareCapturedSize.value = size;
      return _Rig(published: ShareSurface.window, listsSources: false);
    }

    test('of another shape is previewed', () {
      expect(share((width: 1920, height: 1080)).preview, OwnSharePreview.clear);
    });

    test('of our own shape may be ours', () {
      // Scaled down to the chosen quality, so only the shape can be compared.
      expect(
        share((width: 1280, height: 693)).preview,
        OwnSharePreview.mayMirror,
      );
    });

    test('waits for its first picture, then is judged once', () {
      final rig = share(null);
      expect(rig.preview, OwnSharePreview.mayMirror);
      localShareCapturedSize.value = (width: 1920, height: 1080);
      expect(rig.preview, OwnSharePreview.clear);
      // Our window goes full screen, the shape of the shared game.
      rig.window = const Size(1920, 1080);
      localShareCapturedSize.value = (width: 1920, height: 1081);
      expect(rig.preview, OwnSharePreview.clear);
    });
  });

  test('a browser names its choice: a tab, a window or a screen', () {
    OwnSharePreview picked(ShareSurface? surface) {
      localShareSurface.value = surface;
      return _Rig(
        host: ShareHost.browser,
        place: SharedScreenPlace.unknown,
      ).preview;
    }

    expect(picked(ShareSurface.application), OwnSharePreview.clear);
    expect(picked(ShareSurface.window), OwnSharePreview.mayMirror);
    expect(picked(ShareSurface.screen), OwnSharePreview.mayMirror);
    expect(picked(null), OwnSharePreview.mayMirror);
  });
}
