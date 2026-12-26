// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What the Themes page does: use, open and save a file, share, keep, delete,
/// remove and the Space default, one at a time, with the failure kept on the
/// page.
library;

import 'dart:convert';

import 'package:flutter/material.dart' show Brightness, ThemeMode;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart';

import '../../../api_failure.dart';
import '../../../providers/toasts.dart';
import 'my_themes.dart';
import 'resolved_theme.dart';
import 'theme_draft.dart';
import 'theme_file_io.dart';
import 'theme_gallery.dart';
import 'theme_labels.dart';
import 'theme_pictures.dart';
import 'theme_selection.dart';
import 'theme_slot.dart';
import 'theme_source.dart';
import 'theme_store_actions.dart';

/// A failure shown at the top of the page until it is dismissed.
class ThemeGalleryError {
  const ThemeGalleryError(this.message, {this.detail});

  final String message;

  /// The problems a file had, one per line.
  final String? detail;
}

class ThemeGalleryStatus {
  const ThemeGalleryStatus({this.busy = false, this.error});

  /// True while an action runs; every tile and button waits for it.
  final bool busy;
  final ThemeGalleryError? error;
}

class ThemeGalleryStatusController
    extends AutoDisposeNotifier<ThemeGalleryStatus> {
  var _disposed = false;

  @override
  ThemeGalleryStatus build() {
    ref.onDispose(() => _disposed = true);
    return const ThemeGalleryStatus();
  }

  /// Starts an action, clearing the last failure; false while one runs.
  bool _begin() {
    if (_disposed || state.busy) return false;
    state = const ThemeGalleryStatus(busy: true);
    return true;
  }

  void _end(ThemeGalleryError? error) {
    if (!_disposed) state = ThemeGalleryStatus(error: error);
  }

  void dismiss() => state = ThemeGalleryStatus(busy: state.busy);
}

final themeGalleryStatusProvider =
    NotifierProvider.autoDispose<
      ThemeGalleryStatusController,
      ThemeGalleryStatus
    >(ThemeGalleryStatusController.new);

const _full = ThemeGalleryError(
  'This device holds $myThemesMax themes. Delete one first.',
);

const _unplaced =
    'This Space shows the theme without its fade and picture position.';

/// The first three problems a file had, then how many more.
ThemeGalleryError themeFileError(String fileName, List<String> problems) =>
    ThemeGalleryError(
      'Could not open $fileName.',
      detail: [
        ...problems.take(3),
        if (problems.length > 3) 'And ${problems.length - 3} more.',
      ].join('\n'),
    );

/// The page's actions, run through the app's [container] so one outlives the
/// tile, and the page, that started it.
class ThemeGalleryActions {
  ThemeGalleryActions(this.container);

  final ProviderContainer container;

  ThemeGalleryStatusController get _status =>
      container.read(themeGalleryStatusProvider.notifier);

  Future<void> _run(
    String whatFailed,
    Future<ThemeGalleryError?> Function() action,
  ) async {
    final status = _status;
    if (!status._begin()) return;
    ThemeGalleryError? error;
    try {
      error = await action();
    } on ThemePictureNotKept {
      error = const ThemeGalleryError(
        'Could not keep the picture on this device.',
      );
    } catch (e, stack) {
      error = ThemeGalleryError(
        reportFailureSentence(api.LogTag.ui, whatFailed, e, stack),
      );
    }
    status._end(error);
  }

  void _say(String message) => container
      .read(toastsProvider.notifier)
      .show(message, severity: AppToastSeverity.success);

  /// Wears [slot]. One that waits for the device to turn light or dark says
  /// so, since nothing on screen changes; [device] is what it is now.
  Future<void> use(ThemeSlot slot, Brightness device) =>
      _run('use the theme', () async {
        await wearTheme(container, slot);
        final waits =
            container.read(chosenThemeProvider).mode == ThemeMode.system &&
            slot.brightness != device;
        if (waits) {
          _say(
            '${slot.name} is used when this device is '
            '${slot.brightness.name}.',
          );
        }
        return null;
      });

  Future<void> openFile() => _run('open the theme', () async {
    final pick = await container.read(themeFilePickerProvider)();
    if (pick == null) return null;
    final parsed = readThemeFile(pick.bytes);
    final document = parsed.document;
    if (document == null) {
      return themeFileError(pick.fileName, parsed.problems);
    }
    final data = document.picture?.data;
    final picture = data == null ? null : await prepareThemePicture(data);
    if (data != null && picture == null) {
      return themeFileError(pick.fileName, const [
        'Its picture cannot be read.',
      ]);
    }
    final kept = await keepOwnTheme(container, document, bytes: picture?.bytes);
    return kept == null ? _full : null;
  });

  Future<void> saveFile(ThemeEntry entry) => _run('save the file', () async {
    final slot = entry.slot;
    final document = entry.copyable!;
    final file = slot == null
        ? document.copyWith(dropPicture: true)
        : await themeFileOf(container, slot, document: document);
    try {
      await container.read(themeFileSaverProvider)(
        themeFileName(document.name),
        utf8.encode(file.toJsonText()),
      );
      return null;
    } on Object catch (error, stack) {
      api.reportFailure(
        api.LogTag.platform,
        'save the theme file',
        error,
        stack,
      );
      return const ThemeGalleryError('Could not save the file.');
    }
  });

  Future<void> share(ThemeEntry entry) => _run('share the theme', () async {
    final (theme: _, :placed) = await shareTheme(
      container,
      entry.slot!,
      entry.copyable!,
    );
    _say(placed ? 'Shared with this Space.' : _unplaced);
    return null;
  });

  /// Keeps a theme nothing holds any more; it is worn from there.
  Future<void> keep(ThemeSlot slot) => _run('save the theme', () async {
    final kept = await keepOwnTheme(
      container,
      slot.document!,
      bytes: await pictureBytesOf(container, slot),
    );
    if (kept == null) return _full;
    await container
        .read(themeSelectionProvider.notifier)
        .refresh(slot.source, slotOfMine(kept));
    await releasePicture(container, slot.picture);
    return null;
  });

  /// On wears the Space default and its changes; off keeps wearing it as it
  /// is, so nothing repaints. A copy of a theme the app ships goes back to
  /// that one, as the copy leaves the Space with the default.
  Future<void> follow(bool on) => _run(
    on ? 'follow the Space default' : 'stop following the Space default',
    () async {
      final followed = container.read(spaceDefaultSlotProvider);
      if (!on) {
        final listed = container.read(themeGalleryProvider).spaceDefault;
        if (followed == null) return null;
        final shipped =
            listed != null && listed.isShipped && listed.isWorn(followed);
        await wearTheme(container, shipped ? listed.slot! : followed);
        return null;
      }
      if (followed != null) await keepSpacePicture(container, followed);
      await container.read(themeSelectionProvider.notifier).follow();
      return null;
    },
  );

  Future<void> delete(ThemeEntry entry) => _run('delete the theme', () async {
    final id = (entry.slot!.source as MineThemeSource).id;
    await container.read(myThemesProvider.notifier).remove(id);
    await releasePicture(container, entry.slot!.picture);
    return null;
  });

  Future<void> remove(ThemeEntry entry) => _run('remove the theme', () async {
    await removeStoreTheme(container, entry.spaceId!);
    return null;
  });

  /// Makes [entry] what new members see, sharing it first when the Space does
  /// not have it yet; null clears it. The shared copy of a slim-m or plain
  /// theme goes again with the choice, since no list shows it.
  Future<void> setDefault(ThemeEntry? entry) => _run(
    entry == null ? 'clear the Space default' : 'set the Space default',
    () async {
      final before = container.read(themeGalleryProvider).spaceDefault;
      var id = entry?.spaceId;
      final shared = entry != null && id == null;
      if (shared) {
        final (:theme, :placed) = await shareTheme(
          container,
          entry.slot!,
          entry.copyable!,
          author: entry.isShipped ? 'slim-m' : null,
        );
        id = theme.id;
        if (!placed) _say(_unplaced);
      }
      try {
        await setSpaceDefaultTheme(container, id);
      } catch (_) {
        if (shared) await _dropCopy(id!);
        rethrow;
      }
      if (before != null && before.isShipped && before.spaceId != id) {
        await _dropCopy(before.spaceId!);
      }
      return null;
    },
  );

  /// A copy left behind costs the Space one place and nothing else.
  Future<void> _dropCopy(String id) async {
    try {
      await removeStoreTheme(container, id);
    } catch (error, stack) {
      api.AppLog.swallowed(
        api.LogTag.data,
        'Could not remove a copy of a shipped theme',
        error,
        stack,
      );
    }
  }
}

/// The editor on the person's own theme, or on a copy of any other; null when
/// its file cannot be read.
ThemeEditorSeed? editorSeed(ThemeEntry entry) {
  final document = entry.copyable;
  if (document == null) return null;
  final picture = entry.slot?.picture;
  if (entry.slot?.source case MineThemeSource(:final id)) {
    return ThemeEditorSeed(document, mineId: id, picture: picture);
  }
  return ThemeEditorSeed(
    document.copyWith(
      name: themeCopyName(entry.name),
      author: '',
      dropPicture: picture == null,
    ),
    picture: picture,
    startedFrom: entry.id,
  );
}

/// [editorSeed] for the theme worn, whether or not the page lists it.
ThemeEditorSeed wornEditorSeed(ThemeSlot worn, ThemeEntry? listed) =>
    (listed == null ? null : editorSeed(listed)) ??
    ThemeEditorSeed(
      (worn.document ??
              builtInDocument((worn.source as BuiltInThemeSource).choice))
          .copyWith(name: themeCopyName(worn.name), author: ''),
      picture: worn.picture,
      startedFrom: worn.source.key,
    );
