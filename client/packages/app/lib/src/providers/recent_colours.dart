// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The colours picked last anywhere in the app, kept on this device.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' show AppLog, LogTag;

import 'preference_controller.dart';
import 'providers.dart' show preferencesProvider;

const recentColoursKey = 'slimm.recent_colours';

/// Where the canvas kept its own list before there was one for the whole app.
const legacyCanvasColoursKey = 'slimm.canvas.recent_colours';

/// The canvas row shows this many; the picker shows the first [pickerRecentColours].
const recentColoursMax = 5;
const pickerRecentColours = 3;

/// `#rrggbb` strings, newest first.
class RecentColours extends Notifier<List<String>>
    implements RestorablePreference {
  @override
  List<String> build() => const [];

  @override
  Future<void> restore() async {
    try {
      final prefs = await ref.read(preferencesProvider.future);
      final kept = prefs.getStringList(recentColoursKey);
      final stored = kept ?? prefs.getStringList(legacyCanvasColoursKey);
      state = [
        for (final hex in stored ?? const <String>[])
          if (RegExp(r'^#[0-9a-f]{6}$').hasMatch(hex)) hex,
      ].take(recentColoursMax).toList();
      if (kept == null && stored != null) await _save();
    } catch (error, stack) {
      AppLog.swallowed(
        LogTag.data,
        'Could not read the recent colours; using none',
        error,
        stack,
      );
    }
  }

  /// Moves [hex] to the front, dropping the oldest past the limit.
  Future<void> remember(String hex) async {
    final lower = hex.toLowerCase();
    state = [
      lower,
      ...state.where((h) => h != lower),
    ].take(recentColoursMax).toList();
    try {
      await _save();
    } catch (error, stack) {
      AppLog.swallowed(
        LogTag.data,
        'Could not save the recent colours',
        error,
        stack,
      );
    }
  }

  Future<void> _save() async {
    final prefs = await ref.read(preferencesProvider.future);
    await prefs.setStringList(recentColoursKey, state);
  }
}

final recentColoursProvider = NotifierProvider<RecentColours, List<String>>(
  RecentColours.new,
);
