// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:slimm_app/src/features/accounts/providers/account.dart';
import 'package:slimm_app/src/features/accounts/providers/account_slot.dart';
import 'package:slimm_app/src/features/messages/providers/image_cache_preference.dart';
import 'package:flutter/material.dart' show Brightness;
import 'package:slimm_design_system/design_system.dart'
    show AppDensity, AppTokens, ThemeDocument;
import 'package:slimm_app/src/features/settings/providers/display_density.dart';
import 'package:slimm_app/src/features/settings/providers/theme_selection.dart';
import 'package:slimm_app/src/features/settings/providers/theme_slot.dart';
import 'package:slimm_app/src/features/settings/providers/theme_source.dart';
import 'package:slimm_app/src/providers/providers.dart'
    show preferencesProvider;
import 'package:slimm_app/src/providers/space_scoped_preferences.dart';

const _a = 'https://first.example';
const _b = 'https://second.example';

ProviderContainer _containerFor(String origin) {
  final slot = AccountSlot(
    account: Account.forServer(Uri.parse(origin)),
    chooseServer: (slot, server) => throw StateError('unused'),
  );
  return ProviderContainer(
    overrides: [accountSlotProvider.overrideWithValue(slot)],
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('two Spaces hold different values and each shows its own', () async {
    SharedPreferences.setMockInitialValues({});
    final a = _containerFor(_a);
    final b = _containerFor(_b);
    addTearDown(a.dispose);
    addTearDown(b.dispose);

    await a
        .read(messageDensityControllerProvider.notifier)
        .select(AppDensity.compact);
    await b
        .read(messageDensityControllerProvider.notifier)
        .select(AppDensity.spacious);

    final freshA = _containerFor(_a);
    final freshB = _containerFor(_b);
    addTearDown(freshA.dispose);
    addTearDown(freshB.dispose);
    await freshA.read(messageDensityControllerProvider.notifier).restore();
    await freshB.read(messageDensityControllerProvider.notifier).restore();
    expect(freshA.read(messageDensityControllerProvider), AppDensity.compact);
    expect(freshB.read(messageDensityControllerProvider), AppDensity.spacious);
  });

  test('each Space keeps its own copy of its default theme', () async {
    SharedPreferences.setMockInitialValues({});
    ThemeSlot named(String name) => ThemeSlot(
      source: const SpaceThemeSource('t1'),
      document: ThemeDocument.of(
        AppTokens.forest,
        name: name,
        author: 'Ren',
        base: 'forest',
        brightness: Brightness.dark,
      ),
    );
    final a = _containerFor(_a);
    final b = _containerFor(_b);
    addTearDown(a.dispose);
    addTearDown(b.dispose);
    await a.read(spaceDefaultSlotProvider.notifier).set(named('Pine'));
    await b.read(spaceDefaultSlotProvider.notifier).set(named('Dune'));

    final freshA = _containerFor(_a);
    addTearDown(freshA.dispose);
    await freshA.read(spaceDefaultSlotProvider.notifier).restore();
    expect(freshA.read(spaceDefaultSlotProvider)?.name, 'Pine');
  });

  test('values saved before the change become every Space\'s values', () async {
    SharedPreferences.setMockInitialValues({
      messageDensityKey: AppDensity.compact.name,
    });
    for (final origin in [_a, _b]) {
      final c = _containerFor(origin);
      addTearDown(c.dispose);
      await c.read(messageDensityControllerProvider.notifier).restore();
      expect(c.read(messageDensityControllerProvider), AppDensity.compact);
    }
  });

  test('a change in one Space leaves the others on the old value', () async {
    SharedPreferences.setMockInitialValues({
      messageDensityKey: AppDensity.compact.name,
    });
    final a = _containerFor(_a);
    addTearDown(a.dispose);
    await a
        .read(messageDensityControllerProvider.notifier)
        .select(AppDensity.spacious);
    final b = _containerFor(_b);
    addTearDown(b.dispose);
    await b.read(messageDensityControllerProvider.notifier).restore();
    expect(b.read(messageDensityControllerProvider), AppDensity.compact);
  });

  test(
    'removing a value keeps the device-level one from coming back',
    () async {
      SharedPreferences.setMockInitialValues({spaceDefaultSlotKey: '{}'});
      final c = _containerFor(_a);
      addTearDown(c.dispose);
      final prefs = await c.read(preferencesProvider.future);
      expect(prefs.getString(spaceDefaultSlotKey), '{}');

      await prefs.remove(spaceDefaultSlotKey);
      expect(prefs.getString(spaceDefaultSlotKey), isNull);
      expect(prefs.containsKey(spaceDefaultSlotKey), isFalse);

      final other = _containerFor(_b);
      addTearDown(other.dispose);
      final otherPrefs = await other.read(preferencesProvider.future);
      expect(otherPrefs.getString(spaceDefaultSlotKey), '{}');

      await prefs.setString(spaceDefaultSlotKey, '{"a":1}');
      expect(prefs.getString(spaceDefaultSlotKey), '{"a":1}');
    },
  );

  test('a write is visible to a read in the same turn', () async {
    SharedPreferences.setMockInitialValues({});
    final c = _containerFor(_a);
    addTearDown(c.dispose);
    final prefs = await c.read(preferencesProvider.future);

    final pending = prefs.setString(spaceDefaultSlotKey, '{"a":1}');
    expect(prefs.getString(spaceDefaultSlotKey), '{"a":1}');
    await pending;
  });

  test('a write after a removal clears the removal marker', () async {
    SharedPreferences.setMockInitialValues({spaceDefaultSlotKey: '{}'});
    final c = _containerFor(_a);
    addTearDown(c.dispose);
    final prefs = await c.read(preferencesProvider.future);
    await prefs.remove(spaceDefaultSlotKey);
    await prefs.setString(spaceDefaultSlotKey, '{"a":1}');

    final raw = await SharedPreferences.getInstance();
    final scoped = spaceScopedKey(_a, spaceDefaultSlotKey);
    expect(raw.containsKey('$scoped.removed'), isFalse);
  });

  test('device-wide settings are one value for every Space', () async {
    SharedPreferences.setMockInitialValues({});
    final a = _containerFor(_a);
    final b = _containerFor(_b);
    addTearDown(a.dispose);
    addTearDown(b.dispose);
    await a.read(imageCacheLimitControllerProvider.notifier).select(200);
    await b.read(imageCacheLimitControllerProvider.notifier).restore();
    expect(b.read(imageCacheLimitControllerProvider), 200);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.containsKey(imageCacheLimitKey), isTrue);
    expect(
      prefs.getKeys().where((k) => k.contains(imageCacheLimitKey)),
      hasLength(1),
    );
  });

  test('every slimm key in the app is classified one way or the other', () {
    final key = RegExp(r"'(slimm\.[a-z_]+\.[a-z_.]+)'");
    final unclassified = <String>{};
    for (final file
        in Directory('lib')
            .listSync(recursive: true)
            .whereType<File>()
            .where((f) => f.path.endsWith('.dart'))) {
      for (final m in key.allMatches(file.readAsStringSync())) {
        final k = m.group(1)!;
        if (!spaceScopedKeys.contains(k) && !_deviceKeys.contains(k)) {
          unclassified.add(k);
        }
      }
    }
    expect(unclassified, isEmpty, reason: 'classify in decision 0070');
  });
}

/// The device-wide counterpart of [spaceScopedKeys]; see decision 0070.
const _deviceKeys = <String>{
  'slimm.presence.share_listening',
  'slimm.presence.share_spotify',
  'slimm.appearance.custom_theme',
  'slimm.appearance.custom_theme_source',
  'slimm.appearance.dm_rail_rows',
  'slimm.appearance.my_themes',
  'slimm.appearance.high_contrast',
  'slimm.appearance.motion',
  'slimm.appearance.ui_scale',
  'slimm.appearance.reaction_size',
  'slimm.appearance.background.blur',
  'slimm.appearance.background.dim',
  'slimm.appearance.background.has_image',
  'slimm.appearance.background.tone',
  'slimm.appearance.background.vignette',
  'slimm.appearance.background_from',
  'slimm.appearance.background_carried',
  'slimm.appearance.background_carry_accounts',
  'slimm.canvas.recent_colours',
  'slimm.recent_colours',
  'slimm.canvas.self_bubble.hidden',
  'slimm.canvas.snap_to_grid',
  'slimm.canvas.tools_hidden',
  'slimm.database.key',
  'slimm.desktop.window_geometry',
  'slimm.first_run.done.',
  'slimm.layout.rail_width',
  'slimm.media.video_muted',
  'slimm.media.video_shapes',
  'slimm.media.video_volume',
  'slimm.desktop.close_to_tray',
  'slimm.performance.desktop_splash_duration',
  'slimm.performance.desktop_splash_enabled',
  'slimm.performance.image_cache_mb',
  'slimm.performance.message_page_size',
  'slimm.performance.preview_quality',
  'slimm.rail.collapsed_categories',
  'slimm.security.app_lock',
  'slimm.security.app_lock_gave_up',
  'slimm.spotify.account',
  'slimm.spotify.pending',
  'slimm.spotify.tokens',
  'slimm.spotify.tokens.bg',
  'slimm.update.dismissed_version',
  'slimm.updates.automatic',
  'slimm.voice.activity_sensitivity',
  'slimm.voice.audio_input_device_id',
  'slimm.voice.audio_output_device_id',
  'slimm.voice.auto_gain',
  'slimm.voice.call_overlay_corner',
  'slimm.voice.call_overlay_screen',
  'slimm.voice.call_overlay_enabled',
  'slimm.voice.camera_device_id',
  'slimm.voice.camera_on_join',
  'slimm.voice.mirror_self_view',
  'slimm.voice.show_captions',
  'slimm.voice.dock_pinned',
  'slimm.voice.dock_pinned_canvas_default',
  'slimm.voice.dock_pinned_hand_default',
  'slimm.voice.mini_player_corner',
  'slimm.voice.camera_quality',
  'slimm.voice.camera_reach',
  'slimm.voice.echo_cancellation',
  'slimm.voice.call_keybinds_enabled',
  'slimm.voice.even_out_loud',
  'slimm.voice.distrusted_encoder',
  'slimm.voice.distrusted_encoder_app_version',
  'slimm.voice.hardware_acceleration',
  'slimm.voice.hidden_cameras',
  'slimm.voice.input_threshold_auto',
  'slimm.voice.input_threshold_db',
  'slimm.voice.mic_cue_device',
  'slimm.voice.mic_fallback_enabled',
  'slimm.voice.noise_suppression',
  'slimm.voice.participant_screen_volumes',
  'slimm.voice.participant_volumes',
  'slimm.voice.pause_video_when_unfocused',
  'slimm.voice.push_to_talk_enabled',
  'slimm.voice.push_to_talk_key_id',
  'slimm.voice.receive_video_quality',
  'slimm.voice.screen_share_include_audio',
  'slimm.voice.screen_share_allow_annotations',
  'slimm.voice.screen_share_show_cursor',
  'slimm.voice.screen_share_quality',
  'slimm.voice.share_hint_seen',
  'slimm.voice.auto_watch_shares',
  'slimm.voice.auto_watch_cameras',
  'slimm.voice.shortcut_overrides',
  'slimm.voice.speaker_preferred',
  'slimm.voice.studio',
  'slimm.voice.let_other_audio_play',
  'slimm.voice.webrtc_noise_suppression',
  'slimm.whats_new.last_seen_version',
};
