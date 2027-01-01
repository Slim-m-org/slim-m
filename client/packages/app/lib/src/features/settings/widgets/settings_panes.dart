// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Settings as a nav beside a pane, rather than every section stacked in one
/// scroll behind full-width hairlines.
///
/// The old shape put nine sections in a single column, each separated by a
/// divider running the whole width. That reads as one undifferentiated list:
/// nothing tells you how much there is, the dividers compete with the borders
/// of the cards inside each section, and finding "Blocked" means scrolling
/// past six things you were not looking for.
///
/// Here a pane is one idea, its own borders are the only ones in view, and the
/// nav says how many ideas there are.
///
/// **Compact drills rather than navigating.** On a phone the nav *is* the
/// screen and choosing a pane pushes it in, so there is one structure at two
/// widths instead of a separate mobile design to keep in step. The pushed pane
/// is the same widget the wide layout puts on the right.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart' show Consumer;
import 'package:slimm_design_system/design_system.dart';

import '../../../routing/breakpoints.dart';
import '../../../routing/close_screen.dart';
import '../providers/settings_index.dart';
import 'settings_pane.dart';
import 'settings_pane_body.dart';
import 'settings_pane_names.dart';
import 'settings_pane_opener.dart';
import 'settings_panes_nav.dart';
import 'settings_search.dart';
import 'settings_sub_pages.dart';
import 'settings_wide_frame.dart';

export 'settings_pane.dart';
export 'settings_sub_pages.dart';

class SettingsPanesScaffold extends StatefulWidget {
  const SettingsPanesScaffold({
    super.key,
    required this.title,
    required this.groups,
    required this.backTooltip,
    required this.backFallback,
    this.footer,
    this.initialPaneId,
    this.initialPageId,
    this.onPaneChanged,
    this.onPageChanged,
    this.searchEntries = const [],
    this.returnsFromLink = false,
  });

  /// Back from a pane a link opened leaves settings while the nav was never
  /// shown (compact only), so an alert's "View" returns to where it was pressed.
  final bool returnsFromLink;

  final String title;

  /// What the search field above the nav can find; empty hides the field.
  final List<SettingsEntry> searchEntries;

  /// The pane shown first; on a phone this opens straight into it.
  ///
  /// Also the route's own answer: when it changes after the first build the
  /// selection follows, which is how a pane in the URL reaches this widget.
  final String? initialPaneId;

  /// A key of the pane's [SettingsPane.subPages], opened on top of it.
  final String? initialPageId;

  /// Told the pane the user picked, or null for the nav on a phone, so the
  /// route can carry it in its location and a reload lands on the same pane.
  final ValueChanged<String?>? onPaneChanged;

  /// Told the [SettingsSubPage.urlId] on top of a pane whenever it changes.
  final void Function(String paneId, String? pageId)? onPageChanged;
  final List<SettingsPaneGroup> groups;

  /// Names the destination, not just "Back"; see [BackToButton].
  final String backTooltip;
  final String backFallback;

  /// Sign out: pinned under the wide rail, the last row of the list on compact
  /// so it never costs the list its height.
  final Widget? footer;

  @override
  State<SettingsPanesScaffold> createState() => _SettingsPanesScaffoldState();
}

/// Past the target's own fade, so only a highlight nobody consumed is cleared.
const _highlightExpiryDelay = Duration(seconds: 3);

class _SettingsPanesScaffoldState extends State<SettingsPanesScaffold> {
  late String? _selectedId = widget.initialPaneId;
  final _highlight = ValueNotifier<String?>(null);
  Timer? _highlightExpiry;
  // Held here: the two widths build the nav in different places.
  final _searchText = TextEditingController();
  final _navKey = GlobalKey();
  final _stacks = <String, SettingsSubPageStack>{};
  final _pageKeys = Expando<GlobalKey>();

  /// Whether a link opened the pane on screen, with nothing picked since.
  late bool _onLinkedPane = widget.initialPaneId != null;

  /// The page last told to the route, so its own answer is not replayed.
  String? _toldPage;
  bool _quiet = false;

  @override
  void initState() {
    super.initState();
    _openPages(widget.initialPaneId, widget.initialPageId);
  }

  @override
  void dispose() {
    _highlightExpiry?.cancel();
    _highlight.dispose();
    _searchText.dispose();
    for (final stack in _stacks.values) {
      stack.dispose();
    }
    super.dispose();
  }

  @override
  void didUpdateWidget(SettingsPanesScaffold oldWidget) {
    super.didUpdateWidget(oldWidget);
    final linkMoved =
        widget.initialPaneId != oldWidget.initialPaneId &&
        widget.initialPaneId != _selectedId;
    if (linkMoved && _stacks.values.any((s) => s.blocking)) {
      // The question is a route, which cannot be pushed while this builds.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) unawaited(_followLink());
      });
      return;
    }
    if (widget.initialPaneId != oldWidget.initialPaneId) {
      _selectedId = widget.initialPaneId;
    }
    if (widget.initialPageId != _toldPage) {
      _openPages(widget.initialPaneId, widget.initialPageId);
    }
  }

  // One per pane, so its content keeps its state when the window crosses the width that swaps the two-pane layout for the drill-in.
  final _contentKeys = <String, GlobalKey>{};

  GlobalKey _contentKey(SettingsPane pane) =>
      _contentKeys.putIfAbsent(pane.id, GlobalKey.new);

  GlobalKey _pageKey(SettingsSubPage page) => _pageKeys[page] ??= GlobalKey();

  SettingsSubPageStack _stackFor(String paneId) => _stacks.putIfAbsent(
    paneId,
    () => SettingsSubPageStack()..addListener(() => _onStack(paneId)),
  );

  void _onStack(String paneId) {
    if (!mounted || _quiet) return;
    setState(() {});
    final page = _stacks[paneId]!.urlId;
    if (page == _toldPage) return;
    _toldPage = page;
    widget.onPageChanged?.call(paneId, page);
  }

  /// Opens the pages a link names, without telling the route what it said.
  void _openPages(String? paneId, String? pageId) {
    final pane = _pageOf(paneId)?.content(paneId);
    _toldPage = pageId;
    if (pane == null) return;
    final pages = pageId == null ? null : pane.subPages[pageId];
    _quietly(() {
      for (final entry in _stacks.entries) {
        if (entry.key != pane.id) entry.value.clear();
      }
      _stackFor(pane.id).replace(pages?.call() ?? const []);
    });
  }

  void _quietly(VoidCallback change) {
    _quiet = true;
    try {
      change();
    } finally {
      _quiet = false;
    }
  }

  /// Whether every open page and pane draft lets go, asking each that holds something.
  Future<bool> _stacksLetGo() async {
    for (final stack in _stacks.values.toList()) {
      if (!await stack.canLeave()) return false;
    }
    return mounted;
  }

  /// Follows a pane the location moved to (browser Back or Forward) once
  /// nothing unsaved is in the way, or puts the location back if it is kept.
  Future<void> _followLink() async {
    final kept = _selectedId;
    final keptPage = _toldPage;
    if (!await _stacksLetGo()) {
      if (!mounted) return;
      final restorePage = widget.onPageChanged;
      if (keptPage != null && kept != null && restorePage != null) {
        restorePage(kept, keptPage);
      } else {
        widget.onPaneChanged?.call(kept);
      }
      return;
    }
    setState(() => _selectedId = widget.initialPaneId);
    _openPages(widget.initialPaneId, widget.initialPageId);
  }

  /// Runs [then] once the open page and any pane draft let go, and says whether it ran; every stack is cleared first.
  Future<bool> _leave(VoidCallback then) async {
    if (!await _stacksLetGo()) return false;
    _quietly(() {
      for (final s in _stacks.values) {
        s.clear();
      }
    });
    _toldPage = null;
    then();
    return true;
  }

  Future<void> _openFromSearch(
    SettingsEntry entry,
    Future<bool> Function(String id) select,
  ) async {
    _highlightExpiry?.cancel();
    _highlight.value = entry.label;
    final opened = await select(entry.pane);
    if (!mounted) return;
    if (!opened) {
      _highlight.value = null;
      return;
    }
    final page = _pageOf(entry.pane)?.content(entry.pane).subPages[entry.page];
    if (page != null) _stackFor(entry.pane).replace(page());
    // A target that never mounted would otherwise light up whenever it is first built.
    _highlightExpiry = Timer(_highlightExpiryDelay, () {
      if (_highlight.value == entry.label) _highlight.value = null;
    });
  }

  void _close() =>
      unawaited(_leave(() => closeScreen(context, widget.backFallback)));

  void _select(String? id) {
    _onLinkedPane = false;
    setState(() => _selectedId = id);
    widget.onPaneChanged?.call(id);
  }

  List<SettingsPane> get _pages => [
    for (final group in widget.groups) ...group.panes,
  ];

  SettingsPane? _pageOf(String? id) =>
      _pages.where((page) => page.holds(id)).firstOrNull;

  bool get _backLeaves =>
      widget.returnsFromLink && _onLinkedPane && Navigator.of(context).canPop();

  /// Compact back from a pane: to the nav, as its back arrow does.
  void _backToNav() =>
      _backLeaves ? _close() : unawaited(_leave(() => _select(null)));

  @override
  Widget build(BuildContext context) {
    final wide = MediaQuery.sizeOf(context).width >= kSettingsTwoPaneWidth;
    // Wide always shows something: an empty pane beside a nav is a hole.
    final page = _pageOf(_selectedId) ?? (wide ? _pages.firstOrNull : null);
    final pane = page?.content(_selectedId);
    // Around every pane, or the nav would lose its scroll on the way to one with an inner page.
    return Consumer(
      builder: (context, ref, _) =>
          _frame(context, wide, page, pane, pane?.innerPage?.call(ref)),
    );
  }

  Widget _frame(
    BuildContext context,
    bool wide,
    SettingsPane? page,
    SettingsPane? pane,
    SettingsInnerPage? inner,
  ) {
    final stack = pane == null ? null : _stackFor(pane.id);
    final blocking = stack?.blocking ?? false;
    return PopScope(
      canPop: (wide || stack == null) && !blocking,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop || stack == null) return;
        if (!wide && !stack.isEmpty) {
          unawaited(stack.pop());
        } else if (!wide && inner != null) {
          unawaited(_leaveInner(stack, inner));
        } else if (!wide) {
          _backToNav();
        } else {
          _close();
        }
      },
      child: SettingsPaneOpener(
        open: _openPane,
        child: SettingsHighlight(
          notifier: _highlight,
          child: !wide && page != null && pane != null
              ? _compactPane(page, pane, stack!, inner)
              : _withNav(context, wide, page, pane, stack, inner),
        ),
      ),
    );
  }

  Future<void> _leaveInner(
    SettingsSubPageStack stack,
    SettingsInnerPage inner,
  ) async {
    if (await stack.canLeave() && mounted) inner.onBack();
  }

  Widget _paneBody(
    SettingsPane page,
    SettingsPane pane,
    SettingsSubPageStack stack,
    SettingsInnerPage? inner, {
    VoidCallback? onClose,
    bool showHeading = false,
  }) => SettingsPaneBody(
    page: page,
    pane: pane,
    contentKey: _contentKey(pane),
    stack: stack,
    pageKey: _pageKey,
    onTab: (id) => unawaited(_pickTab(pane, id)),
    inner: inner,
    onInnerBack: inner == null
        ? null
        : () => unawaited(_leaveInner(stack, inner)),
    showHeading: showHeading,
    onClose: onClose,
  );

  Future<void> _pickTab(SettingsPane open, String id) async {
    if (id != open.id) await _openPane(id);
  }

  /// Back from there still leads out to where a link came from.
  Future<bool> _openPane(String id) async {
    final linked = _onLinkedPane;
    final opened = await _leave(() => _select(id));
    _onLinkedPane = linked;
    return opened;
  }

  Widget _compactPane(
    SettingsPane pane,
    SettingsPane content,
    SettingsSubPageStack stack,
    SettingsInnerPage? inner,
  ) {
    final page = stack.top;
    final body = SafeArea(
      top: false,
      bottom: false,
      child: _paneBody(pane, content, stack, inner),
    );
    if (page != null && page.ownsHeader) return Scaffold(body: body);
    return Scaffold(
      appBar: AppBar(
        titleSpacing: 0,
        title: Text(page?.title ?? inner?.title ?? pane.label),
        leading: BackToButton(
          fallback: widget.backFallback,
          tooltip:
              page?.backLabel ??
              inner?.backLabel ??
              (_backLeaves ? 'Back' : 'Back to ${widget.title.toLowerCase()}'),
          onBack: page != null
              ? () => unawaited(stack.pop())
              : inner != null
              ? () => unawaited(_leaveInner(stack, inner))
              : _backToNav,
        ),
        actions: page != null
            ? page.actions?.call(context)
            : inner != null
            ? null
            : _compactActions(pane, content),
      ),
      body: body,
    );
  }

  /// The last button's word ends where the content does.
  List<Widget>? _compactActions(SettingsPane pane, SettingsPane content) {
    final actions = settingsPaneActions(pane, content);
    if (actions == null || actions.isEmpty) return null;
    return [...actions, const SizedBox(width: AppSpacing.s8)];
  }

  /// The nav, beside the open pane on a wide window and alone on a compact one.
  Widget _withNav(
    BuildContext context,
    bool wide,
    SettingsPane? page,
    SettingsPane? pane,
    SettingsSubPageStack? stack,
    SettingsInnerPage? inner,
  ) {
    Future<bool> select(String id) => _leave(() => _select(id));

    void onSelect(String id) => unawaited(select(id));

    final nav = SettingsPanesNav(
      key: _navKey,
      groups: widget.groups,
      rail: wide,
      selectedId: page?.id,
      // Wide only: on compact no lit row is ever visible beside its pane.
      showSelection: wide,
      footer: widget.footer,
      searchText: _searchText,
      searchEntries: settingsSearchEntries(widget.groups, widget.searchEntries),
      onSelect: onSelect,
      onSearchOpen: (entry) => unawaited(_openFromSearch(entry, select)),
    );

    if (!wide) {
      return Scaffold(
        appBar: AppBar(
          titleSpacing: 0,
          title: Text(widget.title),
          leading: BackToButton(
            tooltip: widget.backTooltip,
            fallback: widget.backFallback,
          ),
        ),
        body: SafeArea(top: false, bottom: false, child: nav),
      );
    }

    return SettingsWideFrame(
      title: widget.title,
      backTooltip: widget.backTooltip,
      backFallback: widget.backFallback,
      onBack: _close,
      nav: nav,
      page: page == null || pane == null
          ? const SizedBox.shrink()
          : _paneBody(
              page,
              pane,
              stack!,
              inner,
              showHeading: true,
              onClose: _close,
            ),
    );
  }
}
