// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
import 'package:flutter/foundation.dart' show TargetPlatform;
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/voice/widgets/screen_source_sheet.dart';
import 'package:slimm_app/src/features/voice/widgets/video_quality_labels.dart';
import 'package:slimm_rtc/rtc.dart';

void main() {
  const screen = ScreenShareSource(id: '0', name: 'Screen 1');
  const window = ScreenShareSource(id: '42', name: 'Game', isWindow: true);

  test(
    'Windows with window sources says which fullscreen cannot be shared',
    () {
      final caption = screenSourceCaption([
        screen,
        window,
      ], platform: TargetPlatform.windows);
      expect(caption, contains('fullscreen games cannot be shared'));
      expect(caption.length, lessThan(120));
    },
  );

  test('Windows warns that sharing the own window ends when it hides', () {
    const own = ScreenShareSource(
      id: '1',
      name: 'slim-m',
      isWindow: true,
      isOwnWindow: true,
    );

    expect(
      screenSourceCaption([screen, own], platform: TargetPlatform.windows),
      contains('slim-m window ends when you minimize it'),
    );
    expect(
      screenSourceCaption([screen, window], platform: TargetPlatform.windows),
      isNot(contains('slim-m window')),
    );
  });

  test('Linux says that a window share carries the sound of every app', () {
    expect(
      screenSourceCaption([screen, window], platform: TargetPlatform.linux),
      contains('they also hear your other apps'),
    );
    expect(
      screenSourceCaption([screen], platform: TargetPlatform.linux),
      isNot(contains('other apps')),
    );
    expect(
      shareAudioDescription(platform: TargetPlatform.linux),
      contains('every app playing sound'),
    );
    expect(
      shareAudioDescription(platform: TargetPlatform.windows),
      'Includes sound playing on this device.',
    );
  });

  test('an application share says what it sends', () {
    const app = ScreenShareSource(
      id: 'app:7',
      name: 'Notepad (2 windows)',
      isApplication: true,
    );
    expect(
      screenSourceCaption([screen, app], platform: TargetPlatform.windows),
      contains('shares all its windows and only its sound'),
    );
    expect(
      screenSourceCaption([screen, app], platform: TargetPlatform.macOS),
      isNot(contains('only its sound')),
    );
  });

  test('the title names the kinds of source the list holds', () {
    const app = ScreenShareSource(id: 'app:7', name: 'a', isApplication: true);
    expect(screenSourceTitle([screen]), 'Share a screen');
    expect(screenSourceTitle([screen, window]), 'Share a screen or window');
    expect(screenSourceTitle([screen, app]), 'Share a screen or application');
    expect(
      screenSourceTitle([screen, app, window]),
      'Share a screen, application or window',
    );
  });

  test('an application has its own icon and a blank name still reads', () {
    const app = ScreenShareSource(id: 'app:7', name: ' ', isApplication: true);
    expect(screenSourceIcon(app), isNot(screenSourceIcon(window)));
    expect(screenSourceIcon(app), isNot(screenSourceIcon(screen)));
    expect(screenSourceLabel(app), 'Untitled application');
    expect(app.isScreen, isFalse);
    expect(screen.isScreen, isTrue);
  });

  test('a screens-only list or another platform keeps the plain caption', () {
    const plain = 'Everyone in the call sees it until you stop.';
    expect(
      screenSourceCaption([screen], platform: TargetPlatform.windows),
      plain,
    );
    expect(
      screenSourceCaption([screen, window], platform: TargetPlatform.macOS),
      plain,
    );
  });
}
