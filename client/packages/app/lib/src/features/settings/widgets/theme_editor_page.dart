// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The theme editor (decision 0106), a page above Themes in the Appearance
/// pane at every width: the draft's preview pinned under the header, one
/// column of cards, and one pinned footer that saves.
library;

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../../routing/breakpoints.dart';
import '../../../widgets/run_guarded.dart';
import '../providers/my_themes.dart';
import '../providers/theme_draft.dart';
import '../providers/theme_gallery_actions.dart';
import '../providers/theme_links.dart';
import '../providers/theme_store_actions.dart';
import 'settings_disclosure.dart';
import 'settings_draft_guard.dart';
import 'settings_pane_body.dart' show kSettingsWidePaneInset;
import 'settings_section_header.dart';
import 'settings_sub_pages.dart';
import 'theme_colour_panel.dart';
import 'theme_contrast_panel.dart';
import 'theme_editor_details.dart';
import 'theme_editor_footer.dart';
import 'theme_editor_preview.dart';
import 'theme_main_colours.dart';
import 'theme_picture_card.dart';
import 'theme_token_grid.dart';
import 'theme_token_groups_compact.dart';

/// Content this wide opens pickers inline and lays All colours out in tiles.
const _roomyFrom = 480.0;

/// What the header and the footer take together at the usual text size.
const _bars = 130.0;

/// The editor, above whichever page opened it; a null [seed] is a new theme, the one
/// `?page=new-theme` opens.
SettingsSubPage themeEditorSubPage(ThemeEditorSeed? seed) => SettingsSubPage(
  id: 'theme-editor',
  title: seed?.mineId == null ? 'New theme' : 'Edit theme',
  backLabel: 'Back',
  urlId: seed == null ? 'new-theme' : null,
  ownsHeader: true,
  builder: (_) => ThemeEditorPage(seed: seed),
);

class ThemeEditorPage extends ConsumerStatefulWidget {
  const ThemeEditorPage({super.key, this.seed});

  /// What to edit; a new theme that starts as a copy of Dark when null.
  final ThemeEditorSeed? seed;

  @override
  ConsumerState<ThemeEditorPage> createState() => _ThemeEditorPageState();
}

/// Which card an inline picker opened in: Accent is in both.
enum _Place { main, grid }

typedef _OpenPicker = ({
  String token,
  _Place place,
  ThemeDraftMark mark,
  String? note,
});

class _ThemeEditorPageState extends ConsumerState<ThemeEditorPage> {
  late final ThemeDraft _draft = ThemeDraft(
    widget.seed ?? ThemeEditorSeed.fromBase('dark'),
  );
  late final _name = TextEditingController(text: _draft.document.name);
  final _contrastKey = GlobalKey();
  final _pickerKey = GlobalKey();
  final _scroll = ScrollController();
  _OpenPicker? _open;
  String? _error;
  bool _busy = false;
  bool _showsRest = false;

  @override
  void initState() {
    super.initState();
    SettingsSubPages.of(
      context,
    ).setGuard(_DiscardGuard(_draft, _confirmDiscard, saving: () => _busy));
  }

  @override
  void dispose() {
    _scroll.dispose();
    _name.dispose();
    _draft.dispose();
    super.dispose();
  }

  /// Shows [error] under the preview, scrolling back to it.
  void _fail(String error) {
    if (!mounted) return;
    setState(() => _error = error);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scroll.hasClients) return;
      unawaited(
        _scroll.glideTo(
          0,
          duration: AppMotion.reduced(context, AppMotion.base),
          curve: AppMotion.entrance,
        ),
      );
    });
  }

  Future<void> _run(String whatFailed, Future<void> Function() action) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final failure = await runGuarded(whatFailed: whatFailed, action: action);
      if (failure != null && mounted) _fail(failure);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// Keeps the draft and goes back. A new theme is worn at once; an edited one
  /// already shows wherever it is in use.
  Future<void> _save() async {
    if (!_draft.canSave) return;
    _closePicker();
    final container = ProviderScope.containerOf(context, listen: false);
    final device = Theme.of(context).brightness;
    final isNew = _draft.mineId == null;
    await _run('save the theme', () async {
      final MyTheme? saved;
      try {
        saved = await keepDraft(container, _draft);
      } on ThemePictureNotKept {
        _fail('Could not keep the picture on this device.');
        return;
      }
      if (saved == null) {
        _fail('This device holds $myThemesMax themes. Delete one first.');
        return;
      }
      if (isNew) {
        await ThemeGalleryActions(
          container,
        ).use(slotOfMine(saved), showing: device);
      }
      if (!mounted) return;
      _draft.markSaved(saved);
      await _leave();
    });
  }

  /// Back to the page the editor was opened from; asks first when it would
  /// lose something.
  Future<void> _leave() => SettingsSubPages.of(context).pop();

  Future<bool> _confirmDiscard() => confirmDiscardChanges(
    context,
    confirmKey: const Key('theme-editor-confirm'),
  );

  /// Opens [token]'s picker, inline where there is room and as a sheet below.
  Future<void> _tapColour(String token, _Place place, {required bool roomy}) {
    if (!roomy) return showThemeColourSheet(context, _draft, token);
    final open = _open;
    setState(() {
      _open = open?.token == token && open?.place == place
          ? null
          : (
              token: token,
              place: place,
              mark: _draft.mark(),
              note: themeLinkNote(_draft.links, token),
            );
    });
    if (_open != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _reveal(_pickerKey));
    }
    return Future.value();
  }

  /// Closes an inline picker, keeping its colour unless [revert].
  void _closePicker({bool revert = false}) {
    final open = _open;
    if (open == null) return;
    if (revert) _draft.restore(open.mark);
    setState(() => _open = null);
  }

  void _fix(VoidCallback fix) {
    _closePicker();
    fix();
  }

  /// Scrolls [key]'s card into view; [atEnd] scrolls only until its end shows.
  void _reveal(GlobalKey key, {bool atEnd = true}) {
    final target = key.currentContext;
    if (target == null || !mounted) return;
    unawaited(
      Scrollable.ensureVisible(
        target,
        duration: AppMotion.reduced(context, AppMotion.base),
        curve: AppMotion.entrance,
        alignmentPolicy: atEnd
            ? ScrollPositionAlignmentPolicy.keepVisibleAtEnd
            : ScrollPositionAlignmentPolicy.explicit,
      ),
    );
  }

  Widget _picker(String token) => ThemeColourPanel(
    key: _pickerKey,
    draft: _draft,
    token: token,
    note: _open?.note,
    onDone: _closePicker,
    onCancel: () => _closePicker(revert: true),
  );

  String? _openIn(_Place place) => _open?.place == place ? _open?.token : null;

  void _toggleRest(bool open) {
    if (!open && _open?.place == _Place.grid) _closePicker();
    setState(() => _showsRest = open);
  }

  /// The cards that show the draft, rebuilt with every change to it. A failing
  /// check comes up under the colours; one that passes stays in the fold.
  List<Widget> _cards({required bool roomy}) {
    final failing = _draft.failingColours;
    final contrast = KeyedSubtree(
      key: _contrastKey,
      child: ThemeContrastPanel(
        checks: _draft.checks,
        colours: _draft.document.colours,
        onFixColour: (t) => _fix(() => _draft.fixColour(t)),
        onFixAll: () => _fix(_draft.applyAllFixes),
      ),
    );
    return [
      ThemeMainColours(
        colours: _draft.document.colours,
        links: _draft.links,
        failing: failing,
        openToken: _openIn(_Place.main),
        onTap: (t) => unawaited(_tapColour(t, _Place.main, roomy: roomy)),
        picker: _picker,
      ),
      if (failing.isNotEmpty) contrast,
      ThemePictureCard(draft: _draft),
      SettingsSectionCard(
        children: [
          SettingsDisclosure(
            title: 'More',
            summary: 'Start from, all colours',
            toggleKey: const Key('theme-editor-more'),
            onExpandedChanged: _toggleRest,
            children: const [],
          ),
        ],
      ),
      if (_showsRest) ...[
        ThemeEditorBasis(draft: _draft, onStartFrom: _closePicker),
        if (failing.isEmpty) contrast,
        if (roomy)
          ThemeTokenGrid(
            colours: _draft.document.colours,
            links: _draft.links,
            failing: failing,
            openToken: _openIn(_Place.grid),
            onTap: (t) => unawaited(_tapColour(t, _Place.grid, roomy: true)),
            picker: _picker,
          )
        else
          ThemeTokenGroupsCompact(
            draft: _draft,
            onTap: (t) => unawaited(_tapColour(t, _Place.grid, roomy: false)),
          ),
      ],
    ];
  }

  List<Widget> _errorLines() => [
    if (_error case final error?) ...[
      AppErrorState(
        key: const Key('theme-editor-error'),
        message: error,
        onDismiss: () => setState(() => _error = null),
      ),
      const SizedBox(height: AppSpacing.s24),
    ],
  ];

  /// On the row every pane heading sits on, or as the app bar on a phone.
  Widget _header({required bool wide}) {
    final header = SettingsSubPageHeader(
      title: widget.seed?.mineId == null ? 'New theme' : 'Edit theme',
      backLabel: 'Back',
      onBack: () => unawaited(_leave()),
      onClose: SettingsSubPages.closeOf(context),
    );
    if (!wide) return header;
    const inset = kSettingsWidePaneInset;
    return Padding(
      padding: EdgeInsets.fromLTRB(inset.left, inset.top, inset.right, 0),
      child: header,
    );
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      final wide = MediaQuery.sizeOf(context).width >= kSettingsTwoPaneWidth;
      final inset = wide ? AppSpacing.s32 : AppSpacing.s16;
      final content = math.min(box.maxWidth - 2 * inset, kContentColumnMax);
      final roomy = content >= _roomyFrom;
      final room =
          box.maxHeight - MediaQuery.textScalerOf(context).scale(_bars);
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _header(wide: wide),
          Expanded(
            child: CustomScrollView(
              key: const Key('theme-editor-tokens'),
              controller: _scroll,
              slivers: [
                ThemeEditorPreview(draft: _draft, inset: inset, room: room),
                // Not lazy: the footer scrolls to Contrast, which must be built to be found.
                SliverPadding(
                  padding: EdgeInsets.fromLTRB(
                    inset,
                    AppSpacing.s24,
                    inset,
                    AppSpacing.s24,
                  ),
                  sliver: SliverToBoxAdapter(
                    child: AppContentColumn(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          ..._errorLines(),
                          ThemeEditorName(draft: _draft, name: _name),
                          ListenableBuilder(
                            listenable: _draft,
                            builder: (_, _) => Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: _cards(roomy: roomy),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
          ListenableBuilder(
            listenable: _draft,
            builder: (_, _) => ThemeEditorFooter(
              failingChecks: _draft.failing.length,
              nameValid: _draft.nameValid,
              busy: _busy,
              compact: !roomy,
              inset: inset,
              onSave: () => unawaited(_save()),
              onDiscard: () => unawaited(_leave()),
              onFixAll: () => _fix(_draft.applyAllFixes),
              onShowContrast: () => _reveal(_contrastKey, atEnd: false),
            ),
          ),
        ],
      );
    },
  );
}

/// Asks before an edited theme is left; the stack listens through the draft.
class _DiscardGuard implements SettingsLeaveGuard, Listenable {
  _DiscardGuard(this._draft, this._confirm, {required this.saving});

  final ThemeDraft _draft;
  final Future<bool> Function() _confirm;
  final bool Function() saving;

  @override
  bool get blocking => _draft.dirty && !saving();

  @override
  Future<bool> confirmLeave() => _confirm();

  @override
  void addListener(VoidCallback listener) => _draft.addListener(listener);

  @override
  void removeListener(VoidCallback listener) => _draft.removeListener(listener);
}
