// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A page opened full screen on a phone, such as a thread, reserves the home
/// indicator's strip once. Its call strip below the content used to hold the
/// inset while the content held it again, which put a thread's composer about
/// 34pt higher than a channel's.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/routing/modal_page.dart';
import 'package:slimm_app/src/widgets/bottom_edge_safe_area.dart';
import 'package:slimm_design_system/design_system.dart';

const _bottomInset = 34.0;
const _height = 852.0;
const _bar = Key('bottom-bar');

Future<void> _open(WidgetTester tester) async {
  tester.view.physicalSize = const Size(393, _height);
  tester.view.devicePixelRatio = 1.0;
  tester.view.padding = const FakeViewPadding(top: 59, bottom: _bottomInset);
  tester.view.viewPadding = const FakeViewPadding(
    top: 59,
    bottom: _bottomInset,
  );
  addTearDown(tester.view.reset);

  final navigator = GlobalKey<NavigatorState>();
  await tester.pumpWidget(
    ProviderScope(
      child: MaterialApp(
        theme: buildTheme(Brightness.dark, AppTokens.dark),
        navigatorKey: navigator,
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => navigator.currentState!.push(
                modalPage(
                  context,
                  const Column(
                    children: [
                      Spacer(),
                      BottomEdgeSafeArea(
                        child: SizedBox(key: _bar, height: 40),
                      ),
                    ],
                  ),
                ).createRoute(context),
              ),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('open'));
  await tester.pump();
  await tester.pump(const Duration(seconds: 1));
}

void main() {
  testWidgets('a phone page reserves the home indicator strip once', (
    tester,
  ) async {
    await _open(tester);

    expect(
      _height - tester.getRect(find.byKey(_bar)).bottom,
      bottomEdgeInset(_bottomInset),
    );
  });
}
