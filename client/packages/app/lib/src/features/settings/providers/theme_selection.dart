// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The themes this device wears: one light and one dark, whether Light, Dark
/// or the system decides between them, and whether the Space decides instead.
library;

import 'dart:convert';

import 'package:flutter/material.dart' show Brightness, ThemeMode;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' show AppLog, LogTag;

import '../../../providers/preference_controller.dart';
import '../../../providers/providers.dart' show preferencesProvider;
import 'my_themes.dart';
import 'theme_carry_over.dart';
import 'theme_slot.dart';
import 'theme_source.dart';

const themeSelectionKey = 'slimm.appearance.theme_selection';
const spaceDefaultSlotKey = 'slimm.appearance.space_default_slot';

ThemeMode themeModeOf(Brightness kind) =>
    kind == Brightness.light ? ThemeMode.light : ThemeMode.dark;

class ThemeSelection {
  const ThemeSelection({
    this.mode = ThemeMode.system,
    this.light = const ThemeSlot.plainLight(),
    this.dark = const ThemeSlot.plainDark(),
    this.following = true,
  });

  final ThemeMode mode;
  final ThemeSlot light;
  final ThemeSlot dark;

  /// The Space default is worn while the Space has one. On until somebody picks.
  final bool following;

  ThemeSlot slot(Brightness kind) => kind == Brightness.light ? light : dark;

  ThemeSelection copyWith({
    ThemeMode? mode,
    ThemeSlot? light,
    ThemeSlot? dark,
    bool? following,
  }) => ThemeSelection(
    mode: mode ?? this.mode,
    light: light ?? this.light,
    dark: dark ?? this.dark,
    following: following ?? this.following,
  );

  /// This with [slot] in the place of its own kind.
  ThemeSelection withSlot(ThemeSlot slot) => slot.brightness == Brightness.light
      ? copyWith(light: slot)
      : copyWith(dark: slot);

  String toJsonText() => jsonEncode({
    'mode': mode.name,
    'following': following,
    'light': light.toJson(),
    'dark': dark.toJson(),
  });

  /// Null for text this version cannot read; a slot it cannot read goes plain.
  static ThemeSelection? fromJsonText(String text) {
    final raw = jsonDecode(text);
    if (raw is! Map<String, dynamic>) return null;
    final mode = ThemeMode.values.asNameMap()[raw['mode']];
    if (mode == null) return null;
    ThemeSlot read(String key, ThemeSlot plain) {
      final slot = ThemeSlot.fromJson(raw[key]);
      return slot == null || slot.brightness != plain.brightness ? plain : slot;
    }

    return ThemeSelection(
      mode: mode,
      following: raw['following'] == true,
      light: read('light', const ThemeSlot.plainLight()),
      dark: read('dark', const ThemeSlot.plainDark()),
    );
  }
}

class ThemeSelectionController extends Notifier<ThemeSelection>
    implements RestorablePreference {
  var _disposed = false;

  @override
  ThemeSelection build() {
    ref.onDispose(() => _disposed = true);
    return const ThemeSelection();
  }

  /// Reads the choice, or works it out from what an older version stored. The
  /// latter is only written once somebody chooses: before an account is filed
  /// a write would stand for every Space.
  @override
  Future<void> restore() async {
    try {
      final prefs = await ref.read(preferencesProvider.future);
      final text = prefs.getString(themeSelectionKey);
      final stored = text == null ? null : ThemeSelection.fromJsonText(text);
      if (stored != null) {
        if (!_disposed) state = stored;
        return;
      }
      final carried = carryOverOldTheme(prefs);
      if (carried.themes.isNotEmpty) {
        await ref.read(myThemesProvider.notifier).adopt(carried.themes);
        await rememberCarried(prefs, carried.themes);
      }
      if (!_disposed) state = carried.selection;
    } catch (error, stack) {
      AppLog.swallowed(
        LogTag.data,
        'Could not read the chosen themes; using Light and Dark',
        error,
        stack,
      );
    }
  }

  Future<void> setMode(ThemeMode mode) =>
      _write(state.copyWith(mode: mode, following: false));

  /// Wears [slot]: in the place of its own kind, moving Light and Dark with it.
  /// With the system deciding it only fills that place, unless the Space's
  /// theme was [replacingDefault], which was worn whatever the system said.
  Future<void> pick(ThemeSlot slot, {bool replacingDefault = false}) => _write(
    state
        .withSlot(slot)
        .copyWith(
          mode: state.mode == ThemeMode.system && !replacingDefault
              ? ThemeMode.system
              : themeModeOf(slot.brightness),
          following: false,
        ),
  );

  Future<void> follow() => _write(state.copyWith(following: true));

  /// Puts [slot] wherever a theme from [source] is worn, after it changed. One
  /// that turned from dark to light moves over, and leaves the plain one behind.
  Future<void> refresh(ThemeSource source, ThemeSlot slot) async {
    if (state.light.source != source && state.dark.source != source) return;
    final other = slot.brightness == Brightness.light
        ? const ThemeSlot.plainDark()
        : const ThemeSlot.plainLight();
    final moved = state.slot(other.brightness).source == source;
    var next = moved ? state.withSlot(other) : state;
    if (moved && next.mode == themeModeOf(other.brightness)) {
      next = next.copyWith(mode: themeModeOf(slot.brightness));
    }
    await _write(next.withSlot(slot));
  }

  /// Writes a choice that was only worked out so far, before what it was
  /// worked out from changes.
  Future<void> settle() => _write(state);

  Future<void> _write(ThemeSelection next) async {
    if (_disposed) return;
    state = next;
    final prefs = await ref.read(preferencesProvider.future);
    await prefs.setString(themeSelectionKey, next.toJsonText());
  }
}

final themeSelectionProvider =
    NotifierProvider<ThemeSelectionController, ThemeSelection>(
      ThemeSelectionController.new,
    );

/// The Space default as last heard, so it is worn before the first request.
class SpaceDefaultSlotController extends Notifier<ThemeSlot?>
    implements RestorablePreference {
  var _disposed = false;

  @override
  ThemeSlot? build() {
    ref.onDispose(() => _disposed = true);
    return null;
  }

  @override
  Future<void> restore() async {
    try {
      final prefs = await ref.read(preferencesProvider.future);
      final text = prefs.getString(spaceDefaultSlotKey);
      final slot = text == null
          ? oldSpaceDefault(prefs)
          : ThemeSlot.fromJson(jsonDecode(text));
      if (!_disposed) state = slot;
    } catch (error, stack) {
      AppLog.swallowed(
        LogTag.data,
        'Could not read the Space default theme; using none',
        error,
        stack,
      );
    }
  }

  Future<void> set(ThemeSlot? slot) async {
    if (_disposed) return;
    state = slot;
    final prefs = await ref.read(preferencesProvider.future);
    await prefs.setString(spaceDefaultSlotKey, jsonEncode(slot?.toJson()));
  }
}

final spaceDefaultSlotProvider =
    NotifierProvider<SpaceDefaultSlotController, ThemeSlot?>(
      SpaceDefaultSlotController.new,
    );
