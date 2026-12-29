// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The one shape a single-choice preference stored in shared preferences takes:
/// the default holds until [restore] finds a usable stored value, and [select]
/// applies a choice before it persists it.
library;

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'providers.dart';
import 'package:slimm_api/api.dart' show AppLog, LogTag;

/// A controller bootstrap restores before the first frame.
abstract interface class RestorablePreference {
  Future<void> restore();
}

/// A preference chosen from the values of an enum, stored by name.
///
/// A missing, unrecognised or unreadable stored value leaves [fallback] in
/// place: a choice a later version dropped must not throw on an older one.
abstract class EnumPreferenceController<T extends Enum> extends StateNotifier<T>
    implements RestorablePreference {
  EnumPreferenceController(
    this.ref, {
    required this.storageKey,
    required this.choices,
    required T fallback,
  }) : super(fallback);

  final Ref ref;
  final String storageKey;
  final List<T> choices;

  @override
  Future<void> restore() async {
    try {
      final prefs = await ref.read(preferencesProvider.future);
      final stored = prefs.getString(storageKey);
      for (final choice in choices) {
        if (choice.name == stored) {
          state = choice;
          return;
        }
      }
    } catch (error, stack) {
      AppLog.swallowed(
        LogTag.data,
        'Could not read a saved setting; using its default',
        error,
        stack,
      );
    }
  }

  Future<void> select(T choice) async {
    state = choice;
    final prefs = await ref.read(preferencesProvider.future);
    await prefs.setString(storageKey, choice.name);
  }
}

/// An on/off preference kept on this device, [fallback] unless stored otherwise.
///
/// It loads itself when first read, and a choice made while a load is still in
/// flight is the newer truth, so the load never lands on top of it.
abstract class BoolPreferenceController extends Notifier<bool>
    implements RestorablePreference {
  BoolPreferenceController({required this.storageKey, this.fallback = false});

  final String storageKey;
  final bool fallback;

  var _choices = 0;
  var _disposed = false;

  @override
  bool build() {
    _disposed = false;
    ref.onDispose(() => _disposed = true);
    final loaded = ref.read(preferencesProvider).valueOrNull?.get(storageKey);
    unawaited(restore());
    return loaded is bool ? loaded : fallback;
  }

  @override
  Future<void> restore() async {
    final choicesBefore = _choices;
    try {
      final prefs = await ref.read(preferencesProvider.future);
      if (_disposed || _choices != choicesBefore) return;
      state = prefs.getBool(storageKey) ?? fallback;
    } catch (error, stack) {
      AppLog.swallowed(
        LogTag.data,
        'Could not read a saved setting; using its default',
        error,
        stack,
      );
    }
  }

  Future<void> select(bool enabled) async {
    _choices++;
    state = enabled;
    final prefs = await ref.read(preferencesProvider.future);
    await prefs.setBool(storageKey, enabled);
  }
}

/// An integer preference passed through [normalise] and stored as an int.
abstract class IntPreferenceController extends StateNotifier<int>
    implements RestorablePreference {
  IntPreferenceController(
    this.ref, {
    required this.storageKey,
    required this.fallback,
    required this.normalise,
  }) : super(fallback);

  final Ref ref;
  final String storageKey;
  final int fallback;
  final int Function(int) normalise;

  @override
  Future<void> restore() async {
    try {
      final prefs = await ref.read(preferencesProvider.future);
      final stored = prefs.getInt(storageKey);
      if (stored != null) state = normalise(stored);
    } catch (error, stack) {
      AppLog.swallowed(
        LogTag.data,
        'Could not read a saved setting; using its default',
        error,
        stack,
      );
    }
  }

  Future<void> select(int value) async {
    state = normalise(value);
    final prefs = await ref.read(preferencesProvider.future);
    await prefs.setInt(storageKey, state);
  }
}
