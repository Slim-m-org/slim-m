// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The themes this device wears: one light and one dark, whether Light, Dark
/// or the system decides between them, and whether the Space decides instead.
library;

import 'dart:convert';

import 'package:flutter/material.dart' show Brightness, ThemeMode;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:slimm_api/api.dart' show AppLog, LogTag;

import '../../../providers/preference_controller.dart';
import '../../../providers/providers.dart'
    show AppThemeChoice, preferencesProvider, themeChoiceKey;
import '../../accounts/providers/account.dart';
import '../../accounts/providers/account_host.dart';
import '../../accounts/providers/account_providers.dart';
import '../../accounts/providers/account_slot.dart';
import 'my_themes.dart';
import 'theme_carry_over.dart';
import 'theme_carry_over_accounts.dart';
import 'theme_slot.dart';
import 'theme_source.dart';
import 'theme_write_queue.dart';

const themeSelectionKey = 'slimm.appearance.theme_selection';
const spaceDefaultSlotKey = 'slimm.appearance.space_default_slot';

const _halloween = BuiltInThemeSource(AppThemeChoice.halloween);

ThemeMode themeModeOf(Brightness kind) =>
    kind == Brightness.light ? ThemeMode.light : ThemeMode.dark;

class ThemeSelection {
  const ThemeSelection({
    this.mode = ThemeMode.system,
    this.light = const ThemeSlot.plainLight(),
    this.dark = const ThemeSlot.plainDark(),
    this.following = true,
    bool pastHalloween = false,
  }) : _pastHalloween = pastHalloween;

  final ThemeMode mode;
  final ThemeSlot light;
  final ThemeSlot dark;

  /// The Space default is worn while the Space has one. On until somebody picks.
  final bool following;

  final bool _pastHalloween;

  /// Whether Halloween was ever chosen here, which is what still offers it.
  bool get usedHalloween =>
      _pastHalloween || light.source == _halloween || dark.source == _halloween;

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
    pastHalloween: usedHalloween,
  );

  ThemeSelection _withPastHalloween() => ThemeSelection(
    mode: mode,
    light: light,
    dark: dark,
    following: following,
    pastHalloween: true,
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
    if (usedHalloween) 'halloween': true,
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
      pastHalloween: raw['halloween'] == true,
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

  /// Reads the choice, or works it out from what an older version stored.
  @override
  Future<void> restore() async {
    try {
      final prefs = await ref.read(preferencesProvider.future);
      if (_disposed) return;
      final mine = ref.read(myThemesProvider.notifier);
      final slot = ref.read(accountSlotProvider);
      final host = ref.read(accountHostProvider);
      final ThemeSelection read =
          _stored(prefs) ??
          await oneAtATime(prefs, () => _carryOver(prefs, mine, slot, host));
      // What a version before the pair of themes stored is still there.
      final past = prefs.getString(themeChoiceKey) == _halloween.choice.name;
      if (!_disposed) state = past ? read._withPastHalloween() : read;
    } catch (error, stack) {
      AppLog.swallowed(
        LogTag.data,
        'Could not read the chosen themes; using Light and Dark',
        error,
        stack,
      );
    }
  }

  ThemeSelection? _stored(SharedPreferences prefs) {
    final text = prefs.getString(themeSelectionKey);
    return text == null ? null : ThemeSelection.fromJsonText(text);
  }

  /// The choice is written last, so a start cut short is made up for by the
  /// next one, and nothing another Space deletes later changes it.
  Future<ThemeSelection> _carryOver(
    SharedPreferences prefs,
    MyThemesController mine,
    AccountSlot? slot,
    AccountHost? host,
  ) async {
    // Somebody may have chosen while this waited.
    if (_stored(prefs) case final chosen?) return chosen;
    final carried = carryOverOldTheme(prefs);
    final origin = slot?.account?.origin;
    if (slot != null) {
      final filed = host == null ? const <Account>[] : host.filedAccounts;
      // Who has an account here is not known yet, so nothing is settled.
      if (filed == null) return carried.selection;
      final may = await mayCarryOver(prefs, origin, filed.map((a) => a.origin));
      if (!may) return carryOverOldTheme(prefs, background: false).selection;
    }
    if (carried.moved) {
      // Also with none to add: another Space may have added them just now.
      await mine.adopt(prefs, carried.themes);
      await rememberCarried(prefs, carried.themes);
      await prefs.setString(themeSelectionKey, carried.selection.toJsonText());
      if (origin != null) await endCarryOver(prefs, origin);
    }
    return carried.selection;
  }

  Future<void> setMode(ThemeMode mode) =>
      _write(state.copyWith(mode: mode, following: false));

  /// Wears [slot] in the place of its own kind. With [keepsSystem] the system
  /// goes on deciding between that and the other one.
  Future<void> pick(ThemeSlot slot, {bool keepsSystem = false}) => _write(
    state
        .withSlot(slot)
        .copyWith(
          mode: keepsSystem ? ThemeMode.system : themeModeOf(slot.brightness),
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
