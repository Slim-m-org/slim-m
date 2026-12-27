// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The strip at a phone's home indicator has the colour of what stands on it,
/// by the pixels painted: under the message field, an open panel, the
/// keyboard, the call strip, the channel list, a thread and a call.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/background/providers/background_image_store.dart';
import 'package:slimm_app/src/features/background/providers/theme_picture_ref.dart';
import 'package:slimm_app/src/features/composer/providers/composer_panel.dart';
import 'package:slimm_app/src/features/composer/widgets/composer_panel_frame.dart';
import 'package:slimm_app/src/features/settings/providers/theme_slot.dart';
import 'package:slimm_app/src/features/voice/providers/voice_controller.dart';
import 'package:slimm_app/src/features/voice/screens/voice_in_call.dart';
import 'package:slimm_app/src/features/voice/widgets/voice_strip_indicator.dart';

import '../../snapshots/ui_snapshot_themes_fixture.dart';
import '../../support/auto_watch_prefs.dart';
import '../../support/painted_pixels.dart';
import '../../support/phone_theme_rig.dart';
import '../../support/synthetic_png.dart';
import '../voice/voice_snapshot_fixtures.dart';

const _keyboard = 300.0;
const _bottom = 844.0;

/// The outermost pixels, beside every field, avatar, button and emoji.
Rect _edge(double top, [double bottom = _bottom]) =>
    Rect.fromLTRB(0, top, 2, bottom);

final _inCall = voiceControllerProvider.overrideWith(
  (ref) => SnapshotVoiceController(ref, connectedCallState),
);

/// The official theme [id] over one flat colour, so a step can only be a pane's.
ThemeSlot _flatPicture(String id) {
  final slot = officialSlot(id);
  return ThemeSlot(
    source: slot.source,
    document: slot.document,
    picture: const KeptPicture('flat'),
  );
}

void main() {
  setUp(autoWatchPrefs);

  final slots = {
    'a dark picture theme': _flatPicture('low-orbit'),
    'a light picture theme': _flatPicture('heather'),
    'a dark plain theme': officialSlot('fig'),
    'a light plain theme': officialSlot('porcelain'),
  };
  for (final MapEntry(key: id, value: slot) in slots.entries) {
    /// Rounding while a picture fades; a plain surface changes nothing.
    final limit = slot.picture == null ? 0.0 : 1.0;
    final pictures = MemoryBackgroundImageStore();
    final store = backgroundImageStoreProvider.overrideWithValue(pictures);
    setUp(() async {
      final shade = slot.brightness == Brightness.dark ? 255 : 0;
      await pictures.write('flat', solidPng(64, 128, shade: shade));
    });

    Future<void> expectEven(
      WidgetTester tester,
      double top, [
      double bottom = _bottom,
    ]) async {
      final painted = await PaintedPixels.read(tester);
      expect(painted.edges(_edge(top, bottom), limit: limit), isEmpty);
    }

    /// From the top of a bar with a fill of its own, past its border, to the screen's edge.
    Future<void> expectOneFill(WidgetTester tester, Finder bar) async {
      final top = tester.getTopLeft(bar).dy + 2;
      final painted = await PaintedPixels.read(tester);
      expect(painted.colours(_edge(top)), 1);
    }

    testWidgets('$id: under the message field', (tester) async {
      await onPhone(tester, slot, '/channels/c-empty', (rig) async {
        await expectEven(tester, 140);

        tester.view.viewInsets = const FakeViewPadding(bottom: _keyboard);
        tester.view.padding = const FakeViewPadding(top: phoneTopInset);
        await settlePhone(tester);
        await expectEven(tester, 140, _bottom - _keyboard);
      }, overrides: [store]);
    });

    testWidgets('$id: under an open panel', (tester) async {
      await onPhone(tester, slot, '/channels/c-empty', (rig) async {
        rig.container.read(composerPanelProvider('c-empty').notifier).state =
            const ComposerPanelRequest(ComposerPanel.emoji);
        await settlePhone(tester);
        final panel = find.byKey(ComposerPanelFrame.frameKey);
        await expectEven(tester, 140, tester.getTopLeft(panel).dy);
        await expectOneFill(tester, panel);
      }, overrides: [store]);
    });

    testWidgets('$id: under the call strip', (tester) async {
      await onPhone(tester, slot, '/channels/c-empty', (rig) async {
        final strip = find.byKey(voiceStripKey);
        await expectEven(tester, 140, tester.getTopLeft(strip).dy);
        await expectOneFill(tester, strip);
      }, overrides: [store, _inCall]);
    });

    testWidgets('$id: under the call strip of a settings page', (tester) async {
      await onPhone(tester, slot, '/settings', (rig) async {
        await expectOneFill(tester, find.byKey(voiceStripKey).last);
      }, overrides: [store, _inCall]);
    });

    testWidgets('$id: a call, a voice channel and a thread', (tester) async {
      for (final (route, overrides) in <(String, List<Override>)>[
        ('/channels/c-main', [_inCall]),
        ('/channels/c-main', []),
        ('/thread/c-thread', []),
      ]) {
        await onPhone(tester, slot, route, (rig) async {
          await expectEven(tester, 700);
        }, overrides: [store, ...overrides]);
      }
    });

    testWidgets('$id: the channel list', (tester) async {
      await onPhone(tester, slot, '/channels', (rig) async {
        final footer = find.byKey(const Key('rail-footer-padding'));
        await expectOneFill(tester, footer);
      }, overrides: [store]);
    });
  }

  testWidgets("a call runs to the screen's edge, so its dock's shadow is not "
      'cut off above it', (tester) async {
    const slot = ThemeSlot.plainLight();
    await onPhone(tester, slot, '/channels/c-main', (rig) async {
      final stage = find.ancestor(
        of: find.byKey(voiceCallDockKey),
        matching: find.byWidgetPredicate(
          (w) => w is VoiceInCall && w.channelId == 'c-main',
        ),
      );
      expect(tester.getRect(stage).bottom, _bottom);
      expect(
        tester.getRect(find.byKey(voiceCallDockKey)).bottom,
        _bottom - phoneBottomInset,
      );
    }, overrides: [_inCall]);
  });
}
