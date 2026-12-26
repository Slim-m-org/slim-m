// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Keeps this device's copy of the Space default in step with the Space.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' show AppLog, LogTag;

import '../../../providers/providers.dart' show sessionProvider;
import 'theme_selection.dart';
import 'theme_slot.dart';
import 'theme_store.dart';
import 'theme_store_actions.dart';

/// Mirrors the Space default whenever the shared themes load, and clears it
/// when the Space has none. Watched by the app.
final spaceThemeSyncProvider = Provider<void>((ref) {
  if (ref.watch(sessionProvider).tokens == null) return;
  final list = ref.watch(spaceThemesProvider).valueOrNull;
  if (list == null) return;
  final id = list.defaultThemeId;
  final match = list.themes.where((t) => t.id == id).firstOrNull;
  final slot = match == null ? null : slotOfSpace(match);
  final container = ref.container;
  Future.microtask(() => _adopt(container, slot));
});

Future<void> _adopt(ProviderContainer container, ThemeSlot? slot) async {
  final before = container.read(spaceDefaultSlotProvider);
  await container.read(spaceDefaultSlotProvider.notifier).set(slot);
  if (before?.picture != slot?.picture) {
    await releasePicture(container, before?.picture);
  }
  if (slot == null || !container.read(themeSelectionProvider).following) return;
  try {
    await keepSpacePicture(container, slot);
  } catch (error, stack) {
    AppLog.swallowed(
      LogTag.data,
      'Could not keep the Space default picture; it loads when shown',
      error,
      stack,
    );
  }
}
