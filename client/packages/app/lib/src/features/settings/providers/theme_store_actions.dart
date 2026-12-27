// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What wearing, sharing and removing a theme does to this device and the Space.
library;

import 'dart:typed_data';

import 'package:flutter/material.dart' show Brightness, ThemeMode;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart';

import '../../../ids.dart';
import '../../../providers/providers.dart';
import '../../../providers/server_info.dart';
import '../../background/providers/background_image_store.dart';
import '../../background/providers/theme_picture_ref.dart';
import 'my_themes.dart';
import 'official_themes.dart';
import 'resolved_theme.dart';
import 'theme_draft.dart';
import 'theme_pictures.dart';
import 'theme_selection.dart';
import 'theme_slot.dart';
import 'theme_source.dart';
import 'theme_store.dart';

/// Wears [slot], keeping a Space theme's picture here so it stays when the
/// theme is removed from the Space. Following the system goes on only with
/// [keepsSystem].
Future<void> wearTheme(
  ProviderContainer container,
  ThemeSlot slot, {
  bool keepsSystem = false,
}) async {
  await keepSpacePicture(container, slot);
  final chosen = container.read(chosenThemeProvider);
  final leaving = [
    for (final kind in Brightness.values) chosen.slot(kind),
  ].where((s) => s.source != slot.source);
  await container
      .read(themeSelectionProvider.notifier)
      .pick(slot, keepsSystem: keepsSystem && chosen.mode == ThemeMode.system);
  await _releaseAll(container, leaving);
}

/// Fetches a Space theme's picture and keeps it here, once.
Future<void> keepSpacePicture(
  ProviderContainer container,
  ThemeSlot slot,
) async {
  final picture = slot.picture;
  if (picture is! SpacePicture || picture.id.isEmpty) return;
  final store = container.read(backgroundImageStoreProvider);
  if (await store.read(picture.storeName) != null) return;
  final bytes = await container.read(
    spaceThemePictureProvider(picture.id).future,
  );
  await store.write(picture.storeName, bytes);
}

/// Pictures of themes that are still offered though nothing names them, by the
/// name they are stored under.
final heldThemePicturesProvider = Provider<Set<String>>((ref) => {});

/// Deletes [picture] from this device unless it is held or a theme of any
/// account still names it. The one older versions kept always stays: one of them would
/// still look for it after a step back.
Future<void> releasePicture(
  ProviderContainer container,
  ThemePictureRef? picture,
) async {
  final name = picture?.storeName;
  if (picture == null || name == null || name == legacyBackgroundName) return;
  if (container.read(heldThemePicturesProvider).contains(name)) return;
  final store = container.read(backgroundImageStoreProvider);
  final prefs = await container.read(preferencesProvider.future);
  final named = prefs.getKeys().any((key) {
    final keepsThemes =
        key.endsWith(themeSelectionKey) ||
        key.endsWith(spaceDefaultSlotKey) ||
        key == myThemesKey;
    if (!keepsThemes) return false;
    final text = prefs.get(key);
    return text is String &&
        (text.contains('"${picture.key}"') || text.contains('"$name"'));
  });
  if (!named) await store.clear(name);
}

Future<void> _releaseAll(
  ProviderContainer container,
  Iterable<ThemeSlot> slots,
) async {
  for (final slot in slots) {
    await releasePicture(container, slot.picture);
  }
}

Future<Uint8List?> _officialBytes(
  ProviderContainer container,
  String id,
) async {
  final info = await container.read(officialPictureInfoProvider(id).future);
  return info == null
      ? null
      : loadOfficialPicture(container.read(themeAssetsProvider), info.file);
}

/// The full picture behind [slot], or null without one.
Future<Uint8List?> pictureBytesOf(
  ProviderContainer container,
  ThemeSlot slot,
) async => switch (slot.picture) {
  null => null,
  final picture => await _pictureBytes(container, picture),
};

Future<Uint8List?> _pictureBytes(
  ProviderContainer container,
  ThemePictureRef picture,
) async => switch (picture) {
  OfficialPicture(:final id) => await _officialBytes(container, id),
  KeptPicture(:final id) =>
    await container.read(backgroundImageStoreProvider).read(id),
  SpacePicture(:final id) =>
    await container
            .read(backgroundImageStoreProvider)
            .read(picture.storeName) ??
        await container.read(spaceThemePictureProvider(id).future),
};

/// Keeps [document] as an own theme, over [id] when given, with [bytes] as
/// its picture or the one it already has as [picture]. Null when the device
/// is full.
Future<MyTheme?> keepOwnTheme(
  ProviderContainer container,
  ThemeDocument document, {
  String? id,
  String? picture,
  Uint8List? bytes,
}) async {
  final mine = container.read(myThemesProvider.notifier);
  final before = container
      .read(myThemesProvider)
      .where((t) => t.id == id)
      .firstOrNull;
  var name = picture;
  if (bytes != null) {
    name = 'mine-${newThemeId()}';
    final store = container.read(backgroundImageStoreProvider);
    if (!await store.write(name, bytes)) {
      throw const ThemePictureNotKept();
    }
  }
  final saved = await mine.save(document, id: id, picture: name);
  if (saved == null) {
    if (bytes != null) await releasePicture(container, KeptPicture(name!));
    return null;
  }
  final theme = container
      .read(myThemesProvider)
      .firstWhere((t) => t.id == saved);
  await container
      .read(themeSelectionProvider.notifier)
      .refresh(MineThemeSource(saved), slotOfMine(theme));
  if (before?.picture case final old?) {
    await releasePicture(container, KeptPicture(old));
  }
  return theme;
}

/// Keeps what the editor holds, copying a picture that is not this theme's own
/// yet. A picture that is gone is left out. Null when the device is full.
Future<MyTheme?> keepDraft(
  ProviderContainer container,
  ThemeDraft draft,
) async {
  final kept = draft.keptPicture;
  final from = draft.picture;
  final bytes = kept != null
      ? null
      : draft.chosenPicture?.bytes ??
            (from == null ? null : await _pictureBytes(container, from));
  final document = draft.document;
  return keepOwnTheme(
    container,
    document.copyWith(
      name: document.name.trim(),
      dropPicture: kept == null && bytes == null,
    ),
    id: draft.mineId,
    picture: kept,
    bytes: bytes,
  );
}

/// The device refused the picture, so the theme was not saved without it.
class ThemePictureNotKept implements Exception {
  const ThemePictureNotKept();

  @override
  String toString() => 'The picture could not be kept on this device.';
}

/// [slot]'s file with its picture inside, small enough to share.
Future<ThemeDocument> themeFileOf(
  ProviderContainer container,
  ThemeSlot slot, {
  required ThemeDocument document,
}) async {
  final treatment = slot.treatment;
  final bytes = treatment == null
      ? null
      : await pictureBytesOf(container, slot);
  final data = bytes == null
      ? null
      : await shareableThemePicture(bytes, maxBytes: themePictureMaxBytes);
  return data == null
      ? document.copyWith(dropPicture: true)
      : document.copyWith(picture: treatment!.copyWith(data: data));
}

/// Shares [slot] with the Space, under the signed-in member's name unless it
/// names its own [author]. Not [placed] when this server is too old to hold
/// where its picture sits and how it fades, which then stays out of the copy.
Future<({api.SpaceTheme theme, bool placed})> shareTheme(
  ProviderContainer container,
  ThemeSlot slot,
  ThemeDocument document, {
  String? author,
}) async {
  final me = container.read(meProvider).valueOrNull;
  final shown = (me?.displayName ?? me?.username ?? '').trim();
  final file = await themeFileOf(
    container,
    slot,
    document: document.copyWith(
      author:
          author ?? String.fromCharCodes(shown.runes.take(themeNameMaxChars)),
    ),
  );
  final placed =
      !(file.picture?.hasPlacement ?? false) ||
      (await container.read(serverInfoProvider.future)).supportsThemePlacement;
  final shared = await container
      .read(apiProvider)
      .publishSpaceTheme((placed ? file : file.withoutPlacement()).toJson());
  container.invalidate(spaceThemesProvider);
  return (theme: shared, placed: placed);
}

Future<void> removeStoreTheme(ProviderContainer container, String id) async {
  await container.read(apiProvider).deleteSpaceTheme(id);
  container.invalidate(spaceThemesProvider);
}

/// A null [id] clears the Space default.
Future<void> setSpaceDefaultTheme(
  ProviderContainer container,
  String? id,
) async {
  await container.read(apiProvider).setSpaceDefaultTheme(id);
  container.invalidate(spaceThemesProvider);
}
