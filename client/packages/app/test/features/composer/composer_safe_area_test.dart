// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Tests that the composer lifts its message box off the home indicator, and
/// only once: its own padding tucks into the indicator strip instead of
/// stacking on it, which the owner found left too much empty space below.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:slimm_app/src/features/messages/providers/typing_controller.dart';
import 'package:slimm_app/src/features/composer/widgets/composer.dart';
import 'package:slimm_design_system/design_system.dart';

/// An iPhone with a home indicator, in logical points.
const double _topInset = 47;
const double _bottomInset = 34;
const double _viewWidth = 390;
const double _viewHeight = 844;

/// Stands in for the real controller, which would open a websocket
/// subscription the moment the first keystroke reaches it.
class _NoopTyping extends StateNotifier<Set<String>>
    implements TypingController {
  _NoopTyping() : super(const {});

  @override
  void notifyTyping() {}
}

/// The message box, the composer's lowest interactive row.
final _box = find.byKey(const Key('composer-action-bar'));

Future<void> _pumpComposer(
  WidgetTester tester,
  TextEditingController controller,
) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(_viewWidth, _viewHeight);
  tester.view.padding = const FakeViewPadding(
    top: _topInset,
    bottom: _bottomInset,
  );
  tester.view.viewPadding = const FakeViewPadding(
    top: _topInset,
    bottom: _bottomInset,
  );
  addTearDown(tester.view.reset);

  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        typingControllerProvider.overrideWith((ref, _) => _NoopTyping()),
      ],
      child: MaterialApp(
        theme: buildTheme(
          Brightness.light,
          AppTokens.light,
        ).copyWith(platform: TargetPlatform.iOS),
        home: Scaffold(
          body: Column(
            children: [
              const Spacer(),
              Composer(
                controller: controller,
                channelId: 'c1',
                channelName: 'general',
                onSend: (_) async {},
                onTakeLine: (_) => (_) async {},
              ),
            ],
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  late TextEditingController controller;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    controller = TextEditingController();
  });

  tearDown(() => controller.dispose());

  testWidgets('the message box stays clear of the home indicator', (
    tester,
  ) async {
    await _pumpComposer(tester, controller);

    expect(
      tester.getRect(_box).bottom,
      lessThanOrEqualTo(_viewHeight - _bottomInset),
      reason: 'the send row painted under the home indicator before this',
    );
  });

  testWidgets('the space under the message box is the safe area, not more', (
    tester,
  ) async {
    await _pumpComposer(tester, controller);

    expect(
      _viewHeight - tester.getRect(_box).bottom,
      _bottomInset,
      reason:
          'the composer\'s own padding tucks into the home indicator strip '
          'rather than stacking on top of it',
    );
  });
}
