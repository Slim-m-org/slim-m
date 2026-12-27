// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A theme's one menu, its items in the same order for every kind: change it,
/// share it, make it the Space default, save it, who took its picture, and
/// last the one that takes it away.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart';

import '../../../external_link.dart';
import '../../../permissions.dart';
import '../../../widgets/confirm_dialog.dart';
import '../providers/official_themes.dart';
import '../providers/theme_draft.dart';
import '../providers/theme_gallery.dart';
import '../providers/theme_gallery_actions.dart';
import 'theme_broken_placeholder.dart';
import 'theme_preview.dart';
import 'theme_sheet_title.dart';

/// Asks before an own theme is deleted, from its tile or from the editor.
Future<bool> confirmDeleteMyTheme(BuildContext context, String name) =>
    confirmChoice(
      context,
      title: 'Delete $name?',
      message: 'This device holds the only copy.',
      confirmLabel: 'Delete',
      confirmVariant: AppButtonVariant.danger,
      confirmKey: ThemeMenu.confirmKey,
    );

/// Builds each tile's menu items and sheet title.
class ThemeMenu {
  const ThemeMenu({
    required this.actions,
    required this.me,
    required this.openEditor,
  });

  final ThemeGalleryActions actions;
  final api.Me? me;
  final ValueChanged<ThemeEditorSeed> openEditor;

  static const confirmKey = Key('theme-confirm');

  bool get _manages =>
      me?.heldPermissions.hasPermission(Perm.manageServer) ?? false;

  bool _mayRemove(ThemeEntry entry) =>
      entry.kind == ThemeKind.space &&
      (_manages || (me != null && entry.authorId == me!.id));

  /// An own theme becomes the default once it is shared, on its shared tile.
  bool _mayDefault(ThemeEntry entry) =>
      _manages &&
      (entry.isSpaceDefault ||
          entry.slot != null &&
              entry.kind != ThemeKind.mine &&
              entry.kind != ThemeKind.unsaved);

  /// Null for a theme with nothing beyond using it.
  List<Widget> Function(BuildContext, VoidCallback)? itemsFor(
    ThemeEntry entry,
  ) {
    if (_items(entry, null, () {}).isEmpty) return null;
    return (context, close) => _items(entry, context, close);
  }

  List<Widget> _items(
    ThemeEntry entry,
    BuildContext? context,
    VoidCallback close,
  ) {
    final own = entry.kind == ThemeKind.mine;
    final kept = own || entry.kind == ThemeKind.unsaved;
    final seed = editorSeed(entry);
    final credit = entry.credit;
    final last = own || _mayRemove(entry);
    final items = [
      if (seed != null)
        _item(
          own ? 'Edit' : 'Edit a copy',
          own ? AppIcons.edit : AppIcons.copy,
          close,
          () => openEditor(seed),
        ),
      if (kept)
        _item(
          'Share with this Space',
          AppIcons.share,
          close,
          () => actions.share(entry),
        ),
      if (_mayDefault(entry))
        _item(
          entry.isSpaceDefault ? 'Clear Space default' : 'Set as Space default',
          AppIcons.pin,
          close,
          () => actions.setDefault(entry.isSpaceDefault ? null : entry),
        ),
      if (entry.slot != null)
        _item(
          'Save as file',
          AppIcons.download,
          close,
          () => actions.saveFile(entry),
        ),
      if (credit != null)
        _item(
          'About this picture',
          AppIcons.info,
          close,
          () => _showCredit(context!, credit),
        ),
    ];
    return [
      ...items,
      if (last && items.isNotEmpty) const AppMenuDivider(),
      if (last)
        _item(
          own ? 'Delete' : 'Remove',
          AppIcons.delete,
          close,
          () => _takeAway(context!, entry),
          danger: true,
        ),
    ];
  }

  Future<void> _takeAway(BuildContext context, ThemeEntry entry) async {
    if (entry.kind == ThemeKind.mine) {
      if (await confirmDeleteMyTheme(context, entry.name)) {
        await actions.delete(entry);
      }
      return;
    }
    final sure = await confirmChoice(
      context,
      title: 'Remove ${entry.name} for everyone?',
      message: 'People using it keep their copy.',
      confirmLabel: 'Remove',
      confirmVariant: AppButtonVariant.danger,
      confirmKey: confirmKey,
    );
    if (sure) await actions.remove(entry);
  }

  Future<void> _showCredit(BuildContext context, ThemeCredit credit) async {
    final url = credit.url;
    final answer = await confirmDangerousActionOr(
      context,
      title: 'About this picture',
      confirmLabel: 'Close',
      live: (_) => (
        message: credit.text,
        otherLabel: url == null ? null : 'Open its page',
        canConfirm: false,
      ),
    );
    if (answer == ConfirmAnswer.other) await openExternalHttpUrl(url!);
  }

  Widget _item(
    String label,
    IconData icon,
    VoidCallback close,
    FutureOr<void> Function() run, {
    bool danger = false,
  }) => AppMenuItem(
    label: label,
    leading: icon,
    tone: danger ? AppMenuItemTone.danger : AppMenuItemTone.normal,
    onTap: () {
      close();
      unawaited(Future.sync(run));
    },
  );

  /// What a phone's sheet names: a thumbnail, the theme, where it is from.
  Widget sheetHeader(ThemeEntry entry) {
    final slot = entry.slot;
    return ThemeSheetTitle(
      name: entry.name,
      caption: switch (entry.kind) {
        ThemeKind.official => 'Made by slim-m',
        ThemeKind.plain => 'Plain',
        ThemeKind.mine => 'Yours',
        ThemeKind.unsaved => 'Not saved',
        ThemeKind.space when entry.isSpaceDefault =>
          entry.author == null
              ? 'Space default'
              : 'Space default, by ${entry.author}',
        ThemeKind.space =>
          entry.author == null
              ? 'From this Space'
              : 'From this Space, by ${entry.author}',
      },
      preview: slot == null
          ? ThemeBrokenPlaceholder(broken: entry.broken!, compact: true)
          : ThemePreview(slot: slot),
    );
  }
}
