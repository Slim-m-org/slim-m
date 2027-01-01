// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A pane's own content beside the nav or under its app bar, or the sub-page
/// pushed on top of it.
library;

import 'package:flutter/material.dart';
import 'package:slimm_design_system/design_system.dart';

import 'settings_pane.dart';
import 'settings_panes_chrome.dart';
import 'settings_space_note.dart';
import 'settings_sub_pages.dart';
import 'settings_tab_strip.dart';

/// The redesign's pane inset beside a nav, for a pane that kept the default.
const kSettingsWidePaneInset = EdgeInsets.fromLTRB(32, 24, 32, 40);

/// A pane's content, keyed by its id so switching panes does not carry the
/// previous one's scroll offset or form state across, and faded in on that
/// same key; pushed pages stack above it, the lower ones kept alive.
///
/// Capped at [AppContentColumn]'s own width and centred, or a pane's rows
/// stretch across whatever the window happens to be.
class SettingsPaneBody extends StatelessWidget {
  const SettingsPaneBody({
    super.key,
    required this.page,
    required this.pane,
    required this.contentKey,
    required this.onTab,
    required this.stack,
    required this.pageKey,
    this.showHeading = false,
    this.inner,
    this.onInnerBack,
    this.onClose,
  });

  /// The nav's entry, which names the heading and holds the tabs.
  final SettingsPane page;

  /// What [page] shows: itself, or its open tab.
  final SettingsPane pane;

  /// Told the id of the tab that was picked.
  final ValueChanged<String> onTab;

  /// Where the content is one level deeper by its own doing; the tabs step aside.
  final SettingsInnerPage? inner;
  final VoidCallback? onInnerBack;

  /// Owned by the scaffold, so the pane's own state outlives this widget.
  final GlobalKey contentKey;

  final SettingsSubPageStack stack;

  /// One per pushed page, so a page keeps its state across a resize.
  final GlobalKey Function(SettingsSubPage page) pageKey;

  /// Wide only: beside the nav nothing else names the pane, where on compact
  /// the app bar already does.
  final bool showHeading;

  /// Beside a nav: the pane's own close, at the right of its heading.
  final VoidCallback? onClose;

  bool get _hasTabs => page.tabs.length > 1 && inner == null;

  EdgeInsets _padding(BuildContext context) {
    final isDefault = pane.padding == const EdgeInsets.all(AppSpacing.s16);
    // Under an app bar the first section's own top gap is the whole gap.
    final base = switch ((showHeading, isDefault)) {
      (true, true) => kSettingsWidePaneInset,
      (false, true) => EdgeInsets.fromLTRB(
        AppSpacing.s16,
        pane.scrollable || _hasTabs ? 0 : AppSpacing.s16,
        AppSpacing.s16,
        AppSpacing.s16,
      ),
      _ => pane.padding,
    };
    return base + EdgeInsets.only(bottom: MediaQuery.paddingOf(context).bottom);
  }

  Widget _heading(BuildContext context) => switch (inner) {
    final inner? => SettingsInnerHeading(
      inner,
      onBack: onInnerBack ?? inner.onBack,
      onClose: onClose,
    ),
    null =>
      pane.headingBuilder?.call(context, onClose) ??
          SettingsPaneHeading(
            page.label,
            actions: settingsPaneActions(page, pane),
            onClose: onClose,
          ),
  };

  /// The tabs, their labels level with the heading and the line with the cards.
  Widget _tabs(EdgeInsets padding) => Padding(
    padding: EdgeInsets.fromLTRB(
      padding.left - AppSpacing.s4,
      showHeading ? AppSpacing.s8 : 0,
      padding.right - AppSpacing.s4,
      0,
    ),
    child: SettingsTabStrip<String>(
      inset: AppSpacing.s4,
      ruleInset: AppSpacing.s4,
      tabs: [for (final tab in page.tabs) (tab.id, tab.label)],
      selected: pane.id,
      onSelected: onTab,
    ),
  );

  @override
  Widget build(BuildContext context) {
    final pages = stack.pages;
    final padding = _padding(context);
    return SettingsSubPages(
      stack: stack,
      bottomInset: padding.bottom,
      onClose: onClose,
      child: Stack(
        fit: StackFit.expand,
        children: [
          _KeptPage(
            shown: pages.isEmpty,
            child: AppFadeIn(
              key: ValueKey(page.id),
              duration: AppMotion.fast,
              offset: 0,
              child: _column(_body(context, padding)),
            ),
          ),
          for (final (i, page) in pages.indexed)
            _KeptPage(
              shown: i == pages.length - 1,
              fadeKey: ValueKey('${pane.id}/${page.id}'),
              child: page.ownsHeader
                  ? _page(context, page, padding)
                  : _column(_page(context, page, padding)),
            ),
        ],
      ),
    );
  }

  Widget _column(Widget child) => AppContentColumn(
    maxWidth: page.wide ? kSettingsWideContentMax : kContentColumnMax,
    child: child,
  );

  Widget _page(BuildContext context, SettingsSubPage page, EdgeInsets inset) {
    final content = KeyedSubtree(
      key: pageKey(page),
      child: Builder(builder: page.builder),
    );
    if (page.ownsHeader) return content;
    return Padding(
      padding: EdgeInsets.fromLTRB(inset.left, inset.top, inset.right, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (showHeading)
            SettingsSubPageHeader(
              title: page.title,
              backLabel: page.backLabel,
              onBack: () => stack.pop(),
              actions: page.actions?.call(context),
              onClose: onClose,
            ),
          Expanded(child: content),
        ],
      ),
    );
  }

  Widget _body(BuildContext context, EdgeInsets inset) {
    final padding = pane.clearsBottom ? inset.copyWith(bottom: 0) : inset;
    final content = KeyedSubtree(
      key: contentKey,
      child: Builder(builder: pane.builder),
    );
    if (!showHeading && !_hasTabs) {
      return pane.scrollable
          ? _list(padding, [
              if (pane.perSpace) const SettingsSpaceNote(),
              content,
            ])
          : Padding(padding: padding, child: content);
    }
    final under = padding.copyWith(top: 0);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (showHeading)
          Padding(
            padding: padding.copyWith(bottom: 0),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _heading(context),
                if (pane.perSpace) const SettingsSpaceNote(),
              ],
            ),
          ),
        if (_hasTabs) _tabs(padding),
        if (!pane.scrollable) const SizedBox(height: AppSpacing.s16),
        Expanded(
          child: pane.scrollable
              ? _list(under, [content])
              : Padding(padding: under, child: content),
        ),
      ],
    );
  }

  /// Keyed by pane, so a tab does not open where the one before it was scrolled to.
  Widget _list(EdgeInsets padding, List<Widget> children) =>
      ListView(key: ValueKey(pane.id), padding: padding, children: children);
}

/// The title bar buttons of [page] while it shows [pane].
List<Widget>? settingsPaneActions(SettingsPane page, SettingsPane pane) =>
    identical(page, pane) ? pane.actions : [...?page.actions, ...?pane.actions];

/// A layer under the one on top stays built but hidden, so going back finds
/// the pane or page scrolled and filtered as it was left.
class _KeptPage extends StatelessWidget {
  const _KeptPage({required this.shown, required this.child, this.fadeKey});

  final bool shown;

  /// Fades [child] in when shown; null for a layer that fades itself.
  final Key? fadeKey;
  final Widget child;

  @override
  Widget build(BuildContext context) => TickerMode(
    enabled: shown,
    child: ExcludeFocus(
      excluding: !shown,
      child: ExcludeSemantics(
        excluding: !shown,
        child: Offstage(
          offstage: !shown,
          child: fadeKey != null && shown
              ? AppFadeIn(key: fadeKey, offset: AppSpacing.s16, child: child)
              : child,
        ),
      ),
    ),
  );
}
