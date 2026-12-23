// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A button drawn before its font has arrived is as wide as its words once it is there. On the
/// web an emoji font comes that late, and buttons kept the width of the empty boxes before it.
library;

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_design_system/design_system.dart';

Widget _button(Key key) =>
    AppButton(key: key, label: 'Claim', onPressed: () {});

void main() {
  testWidgets('a font that arrives late widens the button', (tester) async {
    final early = GlobalKey();
    final fresh = GlobalKey();
    final showsFresh = ValueNotifier(false);
    addTearDown(showsFresh.dispose);
    final theme = buildTheme(Brightness.light, AppTokens.light);
    await tester.pumpWidget(
      MaterialApp(
        theme: theme,
        home: Scaffold(
            body: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _button(early),
            ValueListenableBuilder(
              valueListenable: showsFresh,
              builder: (_, shows, __) =>
                  shows ? _button(fresh) : const SizedBox.shrink(),
            ),
          ],
        )),
      ),
    );
    final before = tester.getSize(find.byKey(early)).width;

    await tester.runAsync(() async {
      final bytes = File('fonts/IBMPlexSans-Regular.ttf').readAsBytesSync();
      final loader = FontLoader(AppFonts.sans)
        ..addFont(Future.value(ByteData.sublistView(bytes)));
      await loader.load();
    });
    // The engine says so on its own too, but at a moment a test cannot wait for.
    await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
      'flutter/system',
      const JSONMessageCodec().encodeMessage({'type': 'fontsChange'}),
      (_) {},
    );
    showsFresh.value = true;
    await tester.pump();

    final after = tester.getSize(find.byKey(early)).width;
    expect(after, isNot(before));
    expect(after, tester.getSize(find.byKey(fresh)).width);
  });
}
