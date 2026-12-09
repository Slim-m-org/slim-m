// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The profile banner: an image (or gif) when set, the profile colour when
/// not, paused with the window like every animation.
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/members/providers/banner_bytes.dart';
import 'package:slimm_app/src/features/members/widgets/profile_banner.dart';
import 'package:slimm_design_system/design_system.dart';

final _gif = base64Decode(
  'R0lGODlhAQABAIAAAAAAAP///yH5BAEAAAAALAAAAAABAAEAAAIBRAA7',
);

Widget _scope(ProviderContainer container, Widget child) =>
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        theme: buildTheme(Brightness.light, AppTokens.light),
        home: Scaffold(body: child),
      ),
    );

void main() {
  testWidgets(
    'with no banner it draws the profile colour and fetches nothing',
    (tester) async {
      var fetched = false;
      final container = ProviderContainer(
        overrides: [
          bannerBytesProvider.overrideWith((ref, key) async {
            fetched = true;
            return Uint8List.fromList(_gif);
          }),
        ],
      );
      addTearDown(container.dispose);

      await tester.pumpWidget(
        _scope(
          container,
          const ProfileBanner(
            userId: 'u',
            bannerUpdatedAt: null,
            colour: Color(0xFF336699),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byType(Image), findsNothing);
      expect(fetched, isFalse);
      final band = profileBandDecoration(
        const Color(0xFF336699),
        AppTokens.light.surfaceRaised,
      );
      expect(
        find.byWidgetPredicate(
          (w) => w is DecoratedBox && w.decoration == band,
        ),
        findsOneWidget,
      );
    },
  );

  test(
    'a band with no image is one tonal wash of the colour, top to bottom',
    () {
      final band =
          profileBandDecoration(
                const Color(0xFF336699),
                AppTokens.dark.surfaceRaised,
              )
              as BoxDecoration;
      final wash = band.gradient! as LinearGradient;
      expect(
        (wash.begin, wash.end),
        (Alignment.topCenter, Alignment.bottomCenter),
      );
      expect(wash.colors.map((c) => c.a), [
        closeTo(0.45, 0.01),
        closeTo(0.3, 0.01),
      ]);
      expect(wash.colors.map((c) => c.withValues(alpha: 1)).toSet(), {
        const Color(0xFF336699),
      }, reason: 'one colour faded, not a second shade of it');
    },
  );

  test(
    'a colour that is the card surface is nudged so the band still shows',
    () {
      for (final tokens in [AppTokens.light, AppTokens.dark]) {
        final surface = tokens.surfaceRaised;
        final band = profileBandDecoration(surface, surface) as BoxDecoration;
        final top = (band.gradient! as LinearGradient).colors.first;
        expect(
          contrastRatio(Color.alphaBlend(top, surface), surface),
          greaterThan(1.2),
          reason: '${tokens == AppTokens.light ? 'light' : 'dark'} card',
        );
      }
    },
  );

  testWidgets('a set banner draws the image, and a gif holds while unfocused', (
    tester,
  ) async {
    final container = ProviderContainer(
      overrides: [
        bannerBytesProvider.overrideWith(
          (ref, key) async => Uint8List.fromList(_gif),
        ),
      ],
    );
    addTearDown(container.dispose);
    final binding = TestWidgetsFlutterBinding.instance;
    addTearDown(
      () => binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed),
    );

    await tester.pumpWidget(
      _scope(
        container,
        const ProfileBanner(userId: 'u', bannerUpdatedAt: 5, colour: null),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byType(Image), findsOneWidget);
    bool ticking() => tester
        .widget<TickerMode>(
          find
              .ancestor(
                of: find.byType(Image),
                matching: find.byType(TickerMode),
              )
              .first,
        )
        .enabled;
    expect(ticking(), isTrue);

    binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await tester.pumpAndSettle();

    expect(ticking(), isFalse, reason: 'an unfocused window stops the gif');
  });
}
