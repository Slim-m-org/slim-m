// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Appearance with its Themes page and editor in the real settings modal, over
/// a small app to try themes on. The Space, the shipped themes, the picture
/// store, the file picker and saver and the call are fakes a test can turn.
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:slimm_app/src/features/background/providers/background_image_store.dart';
import 'package:slimm_app/src/features/settings/providers/official_themes.dart';
import 'package:slimm_app/src/features/settings/providers/resolved_theme.dart';
import 'package:slimm_app/src/features/settings/providers/settings_index.dart';
import 'package:slimm_app/src/features/settings/providers/theme_draft.dart';
import 'package:slimm_app/src/features/settings/providers/theme_file_io.dart';
import 'package:slimm_app/src/features/settings/providers/theme_selection.dart';
import 'package:slimm_app/src/features/settings/providers/theme_slot.dart';
import 'package:slimm_app/src/features/settings/widgets/appearance_settings_section.dart';
import 'package:slimm_app/src/features/settings/widgets/default_theme_section.dart';
import 'package:slimm_app/src/features/settings/widgets/display_settings_page.dart';
import 'package:slimm_app/src/features/settings/widgets/settings_panes.dart';
import 'package:slimm_app/src/features/settings/widgets/theme_editor_page.dart';
import 'package:slimm_app/src/features/settings/widgets/theme_stage.dart';
import 'package:slimm_app/src/features/settings/widgets/theme_trial_host.dart';
import 'package:slimm_app/src/features/settings/widgets/themes_page.dart';
import 'package:slimm_app/src/features/voice/providers/voice_flags.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_app/src/providers/toasts.dart';
import 'package:slimm_app/src/routing/modal_page.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_platform/testing.dart';
import 'package:slimm_rtc/rtc.dart' show VoiceSessionState;
import 'package:slimm_test_support/slimm_test_support.dart';

import 'themes_fake_space.dart';

const laptop = Size(1280, 900);
const phone = Size(390, 844);

class ThemesRig {
  ThemesRig({
    FakeThemeSpace? space,
    this.assets,
    Map<String, Object> stored = const {},
  }) : space = space ?? FakeThemeSpace() {
    SharedPreferences.setMockInitialValues(stored);
  }

  final FakeThemeSpace space;

  /// The files the app ships; two themes of the rig's own when null.
  final ShippedThemes? assets;
  final pictures = MemoryBackgroundImageStore();
  final saved = <(String, List<int>)>[];
  ThemeFilePick? pick;

  /// Holds the file picker open until a test completes it.
  Completer<ThemeFilePick?>? pickGate;

  /// Presses that reached the app behind settings.
  var pressed = 0;

  final inCall = StateProvider<bool>((ref) => false);

  late final shipped = assets ?? ShippedThemes();

  late final container = ProviderContainer(
    overrides: [
      keyStoreProvider.overrideWithValue(InMemoryKeyStore()),
      apiProvider.overrideWith((ref) => testApi(space.answer)),
      meProvider.overrideWith((ref) async => space.me),
      themeAssetsProvider.overrideWithValue(shipped),
      backgroundImageStoreProvider.overrideWithValue(pictures),
      voiceFlagsProvider.overrideWith(
        (ref) => ref.watch(inCall)
            ? const VoiceFlags(
                channelId: 'c1',
                state: VoiceSessionState.connected,
              )
            : const VoiceFlags(),
      ),
      themeFileSaverProvider.overrideWithValue((name, bytes) async {
        saved.add((name, bytes));
        return true;
      }),
      themeFilePickerProvider.overrideWithValue(
        () => pickGate?.future ?? Future.value(pick),
      ),
      toastsProvider.overrideWith((ref) => _HeldToasts()),
    ],
  );

  /// What was said in toasts, oldest first.
  List<String> get toasts => [
    for (final toast in container.read(toastsProvider)) toast.message,
  ];

  ThemeSelection get selection => container.read(themeSelectionProvider);

  WornTheme get worn => container.read(wornThemeProvider);

  /// [slot] worn as the only theme.
  Future<void> wear(ThemeSlot slot) => container
      .read(themeSelectionProvider.notifier)
      .pick(slot, replacingDefault: true);

  /// Opens settings over the app as a tap on the gear does. [page] is a page
  /// of Appearance (`themes`, `display`, `editor`) or null for the pane.
  Future<void> open(
    WidgetTester tester, {
    String? page,
    ThemeEditorSeed? seed,
    Size size = laptop,
    double textScale = 1,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = textScale;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    addTearDown(container.dispose);
    final router = GoRouter(
      routes: [
        GoRoute(path: '/', builder: (context, _) => _app(context)),
        GoRoute(
          path: '/settings',
          pageBuilder: (context, _) =>
              modalPage(context, _settings(page, seed)),
        ),
      ],
    );
    addTearDown(router.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: Consumer(
          builder: (context, ref, _) {
            final slot = ref
                .watch(wornThemeProvider)
                .showing(tester.platformDispatcher.platformBrightness);
            return MaterialApp.router(
              theme: buildTheme(slot.brightness, slot.tokens),
              themeAnimationDuration: Duration.zero,
              routerConfig: router,
              builder: (_, child) => ThemeTrialHost(child: child!),
            );
          },
        ),
      ),
    );
    await settle(tester);
    await tester.tap(find.text('open settings'));
    await settle(tester);
    await settle(tester);
  }

  Widget _app(BuildContext context) => Scaffold(
    body: ListView(
      key: const Key('app-behind'),
      children: [
        TextButton(
          onPressed: () => context.push('/settings'),
          child: const Text('open settings'),
        ),
        for (var i = 0; i < 40; i++)
          TextButton(onPressed: () => pressed++, child: Text('message $i')),
      ],
    ),
  );
}

/// Keeps every toast until read, so none leaves a dismissal timer behind.
class _HeldToasts extends ToastsController {
  @override
  int show(
    String message, {
    AppToastSeverity severity = AppToastSeverity.info,
    Duration duration = ToastsController.defaultDuration,
    String? actionLabel,
    VoidCallback? onAction,
  }) => super.show(
    message,
    severity: severity,
    duration: Duration.zero,
    actionLabel: actionLabel,
    onAction: onAction,
  );
}

Widget _settings(String? page, ThemeEditorSeed? seed) => SettingsPanesScaffold(
  title: 'Settings',
  backTooltip: 'Back to channels',
  backFallback: '/',
  initialPaneId: page == 'space' ? 'space' : 'appearance',
  initialPageId: page == 'space' ? null : page,
  searchEntries: const [SettingsEntry('other', 'Other setting')],
  groups: [
    SettingsPaneGroup(
      label: 'App',
      panes: [
        SettingsPane(
          id: 'appearance',
          label: 'Appearance',
          builder: (_) => const AppearanceSettingsSection(),
          subPages: {
            'themes': () => [themesSubPage()],
            'display': () => [displaySubPage()],
            'editor': () => [themesSubPage(), themeEditorSubPage(seed)],
          },
        ),
        SettingsPane(
          id: 'space',
          label: 'Customize',
          builder: (_) => const DefaultThemeSection(),
        ),
        SettingsPane(
          id: 'other',
          label: 'Other',
          builder: (_) => const Text('other pane'),
        ),
      ],
    ),
  ],
);

Finder byKey(String key) => find.byKey(Key(key));

Finder themeTile(String id) => byKey('theme-$id');

/// Past a page's fade, a menu's entrance or an action.
Future<void> settle(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 600));
}

/// Lets a picture decode, which happens outside the fake clock.
Future<void> decode(WidgetTester tester) async {
  for (var i = 0; i < 4; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 40)),
    );
    await tester.pump();
  }
}

/// Scrolls the Themes page until [finder] is on screen.
Future<void> reveal(WidgetTester tester, Finder finder) async {
  await tester.scrollUntilVisible(
    finder,
    200,
    scrollable: find
        .descendant(
          of: byKey('themes-page-list'),
          matching: find.byWidgetPredicate(
            (w) => w is Scrollable && w.axis == Axis.vertical,
          ),
        )
        .first,
  );
  await settle(tester);
}

/// Brings [finder] into view, then taps it and lets the result land.
Future<void> tapIn(WidgetTester tester, Finder finder) async {
  if (finder.evaluate().isEmpty) await reveal(tester, finder);
  await tester.ensureVisible(finder);
  await settle(tester);
  await tester.tap(finder);
  await settle(tester);
}

bool saveEnabled(WidgetTester tester) =>
    !tester.widget<AppButton>(byKey('theme-editor-save')).disabled;

/// A document that fails the contrast floors: primary text the colour of the surfaces.
ThemeDocument failingDocument() {
  final document = themeDoc('Faint', tokens: AppTokens.dark, base: 'dark');
  return document.copyWith(
    colours: {
      ...document.colours,
      'textPrimary': document.colours['surfaceBase']!,
    },
  );
}

/// The JSON a picked theme file holds.
ThemeFilePick themeFile(ThemeDocument document, {String name = 'a.json'}) =>
    ThemeFilePick(fileName: name, bytes: utf8.encode(document.toJsonText()));

/// The accent the editor's preview is drawn with.
Color stageAccent(WidgetTester tester) =>
    tester.widget<ThemeStage>(byKey('theme-editor-preview')).tokens.accent;
