// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/voice/widgets/screen_source_sheet.dart';
import 'package:slimm_rtc/rtc.dart';

void main() {
  const screen = ScreenShareSource(id: '0', name: 'Screen 1');
  const window = ScreenShareSource(id: '42', name: 'Game', isWindow: true);

  test(
    'Windows with window sources says which fullscreen cannot be shared',
    () {
      final caption = screenSourceCaption([screen, window], windows: true);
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
      screenSourceCaption([screen, own], windows: true),
      contains('slim-m window ends when you minimize it'),
    );
    expect(
      screenSourceCaption([screen, window], windows: true),
      isNot(contains('slim-m window')),
    );
  });

  test('an application share says what it sends', () {
    const app = ScreenShareSource(
      id: 'app:7',
      name: 'Notepad (2 windows)',
      isApplication: true,
    );
    expect(
      screenSourceCaption([screen, app], windows: true),
      contains('shares all its windows and only its sound'),
    );
    expect(
      screenSourceCaption([screen, app], windows: false),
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
    expect(screenSourceCaption([screen], windows: true), plain);
    expect(screenSourceCaption([screen, window], windows: false), plain);
  });
}
