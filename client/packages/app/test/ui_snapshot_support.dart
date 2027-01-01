// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The fixture the UI snapshot matrix renders: real fonts, a seeded session,
/// a seeded local store, and a container wired like the app's.
///
/// Kept out of the test file so the matrix there stays a list of sizes.
///
/// **Every PNG this writes is rasterised in software** (`flutter test` has
/// no GPU), which used to lie about a `BoxShadow`: `support/real_shadows.
/// dart`'s own doc comment tells the whole story, now closed here by
/// [withRealShadows] after misleading five review passes into reading the
/// floating dock's shadow as a hard-edged defect. A thin
/// diagonal stroke can still appear broken or dotted even when the
/// underlying geometry is correct - see `visual_render_support.dart`'s own
/// doc comment in the voice_canvas package for that one, which is a real,
/// unrelated antialiasing limit rather than a fixable framework flag.
library;

import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/sync/providers/shown_sync_status.dart';
import 'package:slimm_app/main.dart' show appChromeBuilder;
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_data/data.dart';

import 'support/mid_flight_capture.dart';
import 'support/real_shadows.dart';
import 'ui_snapshot_fixture.dart';

export 'ui_snapshot_fixture.dart';
export 'ui_snapshot_fonts.dart'
    show emojiFontPath, loadEmojiFont, loadFontFamily, loadRealFonts;
export 'ui_snapshot_fixture_data.dart'
    show
        fixtureAnalyticsEnabled,
        fixtureCategories,
        fixtureChannels,
        fixtureClient,
        fixtureResponse,
        fixtureMessages;

/// The widths that take a different branch, not a catalogue of devices.
///
/// The first six are device shapes, kept for general coverage.
/// The rest are pairs straddling one specific pixel a real layout branches
/// on - `kCompactWidth`, `LayoutClass`'s own second boundary, and three more
/// local to `onboarding_shell.dart` and `settings_panes.dart` - a width one
/// round number away from a boundary can sit entirely on one side of it and
/// never prove the other side renders at all.
const viewports = <String, Size>{
  'phone-portrait': Size(390, 844),
  'phone-landscape': Size(844, 390),
  'phone-320': Size(320, 640),
  'tablet-portrait': Size(834, 1194),
  'desktop-narrow': Size(900, 600),
  'desktop': Size(1400, 880),
  // kCompactWidth (design_system/app_metrics.dart): touch density and modal presentation.
  'compact-599': Size(599, 844),
  'compact-600': Size(600, 844),
  // LayoutClass.medium/expanded (routing/breakpoints.dart): the member pane.
  'expanded-999': Size(999, 844),
  'expanded-1000': Size(1000, 844),
  // onboarding_shell's brand-panel floor (900).
  'onboarding-899': Size(899, 844),
  'onboarding-900': Size(900, 844),
  // onboarding_shell's stepper label threshold (420 of content width, window less padding).
  'stepper-467': Size(467, 844),
  'stepper-468': Size(468, 844),
  // settings_panes's two-pane floor (800).
  'settings-799': Size(799, 844),
  'settings-800': Size(800, 844),
  // The laptop and full-hd windows the canvas dock's row count is judged at.
  'laptop-1280': Size(1280, 900),
  'laptop-1440': Size(1440, 900),
  'full-hd': Size(1920, 1080),
};

/// A phone and a desktop render: the pair every standalone screen samples by
/// default, adding only the breakpoint pair its own layout actually owns.
const phoneAndDesktop = ['phone-portrait', 'desktop'];

/// Straddles `kCompactWidth`, the touch-density and modal-presentation
/// boundary every settings and admin screen shares.
const compactBracket = ['compact-599', 'compact-600'];

/// Passed as `theme` to [renderSurface] to check and capture both themes from
/// one mount; the snapshot name must then end in this value, which becomes
/// `dark` and `light` in the two capture names.
const darkAndLight = 'dark+light';

/// The palettes a capture can be named for; the plain `dark` and `light` are the matrix's own pair.
final snapshotThemes = <String, ({Brightness brightness, AppTokens tokens})>{
  'dark': (brightness: Brightness.dark, tokens: AppTokens.dark),
  'light': (brightness: Brightness.light, tokens: AppTokens.light),
  'soft': (brightness: Brightness.dark, tokens: AppTokens.soft),
  'forest': (brightness: Brightness.dark, tokens: AppTokens.forest),
  'halloween': (brightness: Brightness.dark, tokens: AppTokens.halloween),
};

/// The theme a capture named for [theme] renders in.
ThemeData snapshotThemeData(String theme) => buildTheme(
  snapshotThemes[theme]!.brightness,
  snapshotThemes[theme]!.tokens,
);

/// [renderSurfaceThemes] for a test that pumps its own tree: with [build]
/// already mounted and settled in dark, runs [check] in dark, then swaps the
/// theme in place and runs it again in light, so the setup is paid once.
Future<void> checkDarkThenLight(
  WidgetTester tester,
  Widget Function(String theme) build,
  Future<void> Function(String theme) check,
) async {
  for (final theme in const ['dark', 'light']) {
    if (theme != 'dark') {
      await tester.pumpWidget(build(theme));
      await tester.pump();
      // MaterialApp animates the theme, then Material animates its text style towards it, so it takes two frames.
      await tester.pump(const Duration(milliseconds: 350));
      await tester.pump(const Duration(milliseconds: 350));
    }
    await check(theme);
  }
}

/// Where PNGs land. Gitignored: these are for looking at, not for diffing.
const snapshotDir = 'build/ui-snapshots';

/// Set SLIMM_UI_SNAPSHOTS=1 to write them. Unset, the matrix still runs and
/// still asserts no overflow, which is the part that belongs in CI.
bool get writingSnapshots => Platform.environment['SLIMM_UI_SNAPSHOTS'] == '1';

/// Key on the boundary the PNG is taken from.
const snapshotBoundary = Key('ui_snapshot_boundary');

/// Rasterising is engine work the test's fake clock never completes, so it
/// has to run in the real zone or the test hangs holding a finished image.
Future<void> writeSnapshot(WidgetTester tester, String name) async {
  if (!writingSnapshots) return;
  final boundary = tester.renderObject<RenderRepaintBoundary>(
    find.byKey(snapshotBoundary),
  );
  await withRealShadows(tester, boundary, () async {
    await tester.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: 2);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      image.dispose();
      Directory(snapshotDir).createSync(recursive: true);
      File(
        '$snapshotDir/$name.png',
      ).writeAsBytesSync(bytes!.buffer.asUint8List());
    });
  });
}

/// Disposing before unmounting is what stops a pending debounce (the member
/// roster's, the read marker's) from outliving the test and hanging it.
Future<void> teardownFixture(
  WidgetTester tester,
  ProviderContainer container,
  SlimmDatabase db,
) async {
  container.dispose();
  await tester.pumpWidget(const SizedBox());
  await tester.pump(const Duration(seconds: 1));
  await db.close();
}

/// Runs [body], then [teardownFixture] even when [body] throws, so a failing
/// assertion is not buried under the pending timers the skipped teardown leaves.
Future<void> withFixtureTeardown(
  WidgetTester tester,
  ({ProviderContainer container, SlimmDatabase db}) fixture,
  Future<void> Function() body,
) async {
  try {
    await body();
  } finally {
    await teardownFixture(tester, fixture.container, fixture.db);
  }
}

/// Builds the router at [route], pumps two frames to settle on-mount
/// animations, writes the snapshot and asserts no overflow. Shared by every
/// surface table across every `ui_snapshot_*_test.dart` file, so a surface
/// added in one file renders exactly the way the rest of the matrix does.
///
/// [settleJoinTransition] is for a controller whose *outcome* (not its
/// initial state) is what the snapshot wants, `AttemptedJoinVoiceController`'s
/// own shape: its first build still shows `VoiceScreen`'s 'joining' stage,
/// and the real terminal state only lands from a post-frame callback fired
/// during the first `pump()` below, one frame after `AppFadeIn` remounts
/// under a new key for the new stage. That remount's own entrance ticker
/// has not been given a frame to start on yet - the same t=0 trap the
/// two-pump comment below already names, one layer later - so it needs a
/// third pump to settle rather than the usual two. Confirmed by looking:
/// without this, `voice-rejoin-*` and `who-is-here-*` rendered a fully
/// blank body, not merely an unsettled fade.
///
/// [settleNestedResolve] is for a widget whose own `initState` fires a
/// *second*, nested async resolve after it mounts - `ReportCard`'s own
/// shape (see PR #545 ("report card overflow")) - which the two
/// pumps above do not reach: they settle the list that creates the widget,
/// not what that widget goes on to do once it exists. One further bare
/// pump is what [expectSettled] itself proved sufficient to let it land, so
/// this is that same pump, run before anything is captured or asserted
/// rather than after, so the capture shows the resolve rather than the
/// placeholder ahead of it.
/// [knownTransient] is for a surface where [expectSettled] finding a real
/// difference is not a defect - two valid states along one loading
/// sequence, never a placeholder standing in for content - see that
/// function's own doc for the one surface this is true of today.
/// [allowNoText] passes straight through to [expectSettled]'s own blank
/// check, for the rare surface that is genuinely text-free.
/// [textScaler] layers a scale over the ambient one (a copy of it, one field
/// changed - the same shape `design_system`'s `surfaces_test.dart` already
/// uses and is allowlisted for) rather than replacing it, so dark/light and
/// platform brightness stay whatever the ambient `MediaQueryData` says;
/// `ui_snapshot_text_scale_test.dart` is what actually sets it.
///
/// The last timed pump below exists for the fade-behind-the-capture shape:
/// `AppAsyncView` mounts resolved content inside an `AppFadeIn` whose ticker
/// starts when the DATA mounts, so a fetch resolving on the budget's final
/// frame put a whole admin pane on screen at opacity zero - present in the
/// tree, absent from the pixels, and stable enough to pass a bare-pump
/// settle check. Four of five probed admin routes were captured that way
/// (2026-09-03). The frame is 350ms, past `AppMotion.slow`'s 280ms ceiling,
/// and [expectSettled]'s own timed pumps now fail anything still later.
Future<void> renderSurface(
  WidgetTester tester,
  String route,
  String viewportName,
  String theme,
  String snapshotName, {
  List<Override> overrides = const [],
  bool settleJoinTransition = false,
  bool settleNestedResolve = false,
  bool knownTransient = false,
  bool allowNoText = false,
  TextScaler? textScaler,
  Future<void> Function(WidgetTester tester)? afterSettle,
  List<Widget> overlays = const [],
}) => renderSurfaceThemes(
  tester,
  route,
  viewportName,
  theme == darkAndLight ? const ['dark', 'light'] : [theme],
  (t) => theme == darkAndLight
      ? snapshotName.substring(0, snapshotName.length - theme.length) + t
      : snapshotName,
  overrides: overrides,
  settleJoinTransition: settleJoinTransition,
  settleNestedResolve: settleNestedResolve,
  knownTransient: knownTransient,
  allowNoText: allowNoText,
  textScaler: textScaler,
  afterSettle: afterSettle,
  overlays: overlays,
);

/// [renderSurface] for several [themes] in one mount: the surface is built and
/// settled in the first theme, captured, then the theme is switched in place
/// and settled again before each further capture, so the shell, fonts and
/// fixture are paid for once per viewport instead of once per theme.
///
/// [overlays] stack above the routed tree like `main.dart`'s own overlays.
///
/// [snapshotNameFor] maps a theme to the capture name, so the files written
/// are the ones a per-theme [renderSurface] would write.
Future<void> renderSurfaceThemes(
  WidgetTester tester,
  String route,
  String viewportName,
  List<String> themes,
  String Function(String theme) snapshotNameFor, {
  List<Override> overrides = const [],
  bool settleJoinTransition = false,
  bool settleNestedResolve = false,
  bool knownTransient = false,
  bool allowNoText = false,
  TextScaler? textScaler,
  Future<void> Function(WidgetTester tester)? afterSettle,
  List<Widget> overlays = const [],
}) async {
  tester.view.physicalSize = viewports[viewportName]!;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);

  // The rig never connects, and the capture must not flip to the offline words halfway.
  final fixture = await fixtureContainer(
    extraOverrides: [
      saysOfflineProvider.overrideWithValue(false),
      ...overrides,
    ],
  );
  await withFixtureTeardown(tester, fixture, () async {
    final router = fixtureRouter(route);
    Widget build(String theme) {
      final app = MaterialApp.router(
        debugShowCheckedModeBanner: false,
        theme: buildTheme(
          snapshotThemes[theme]!.brightness,
          snapshotThemes[theme]!.tokens,
        ),
        routerConfig: router,
        // The same wrapper main.dart ships, so density matches the app.
        builder: overlays.isEmpty
            ? appChromeBuilder
            : (context, child) => Stack(
                children: [appChromeBuilder(context, child), ...overlays],
              ),
      );
      final surface = RepaintBoundary(
        key: snapshotBoundary,
        child: textScaler == null
            ? app
            : Builder(
                builder: (context) => MediaQuery(
                  data: MediaQuery.of(context).copyWith(textScaler: textScaler),
                  child: app,
                ),
              ),
      );
      return UncontrolledProviderScope(
        container: fixture.container,
        // A turned phone is as wide as a small window; only the finger tells them apart.
        child: viewportName.startsWith('phone')
            ? AppPointerInput(initial: AppPointerKind.touch, child: surface)
            : surface,
      );
    }

    await tester.pumpWidget(build(themes.first));
    if (isModalFixtureRoute(route)) {
      // Settle at the base first, then push: see isModalFixtureRoute's doc.
      await tester.pump();
      unawaited(router.push(route));
    }
    // Two pumps settle on-mount entrance animations (a ticker's first frame is its own t=0) without pumpAndSettle, which would hang on the states that show a perpetual spinner.
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    if (settleJoinTransition) {
      await tester.pump(const Duration(milliseconds: 350));
    }
    if (settleNestedResolve) {
      await tester.pump();
    }
    // A fetch landing on the final frame above mounts its fade at t=0; one more timed frame lets it land - see this function's own doc.
    await tester.pump(const Duration(milliseconds: 350));
    if (afterSettle != null) {
      await afterSettle(tester);
      await tester.pump(const Duration(milliseconds: 350));
    }
    Object? firstException;
    for (final theme in themes) {
      if (theme != themes.first) {
        await tester.pumpWidget(build(theme));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));
      }
      final snapshotName = snapshotNameFor(theme);
      // Before writeSnapshot: its own extra pumps could mask what this looks for.
      await expectSettled(
        tester,
        snapshotName,
        knownTransient: knownTransient,
        allowNoText: allowNoText,
      );

      await writeSnapshot(tester, snapshotName);

      // pumpWidget already rethrows an overflow, so reaching here is the assertion.
      firstException ??= tester.takeException();
    }
    // Raised after every theme is captured, so one failing theme still writes the files its own test would.
    expect(firstException, isNull);
  });
}
