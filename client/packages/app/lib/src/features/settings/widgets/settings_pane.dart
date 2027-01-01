// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The data a settings nav is built from: a pane and the group it sits in.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart' show WidgetRef;
import 'package:slimm_design_system/design_system.dart';

import 'settings_sub_pages.dart';

/// How wide a [SettingsPane.wide] pane may get, matching the room a Space
/// settings panel leaves beside the nav (decision 0061).
const double kSettingsWideContentMax = 880;

/// One entry in the nav and the pane it opens, or one tab of such a pane.
class SettingsPane {
  const SettingsPane({
    required this.id,
    required this.label,
    required this.builder,
    this.icon,
    this.badge,
    this.scrollable = true,
    this.padding = const EdgeInsets.all(AppSpacing.s16),
    this.clearsBottom = false,
    this.actions,
    this.wide = false,
    this.perSpace = false,
    this.headingBuilder,
    this.innerPage,
    this.subPages = const {},
    this.words = const [],
  }) : tabs = const [];

  /// A page made of [tabs], each a pane of its own that a link or search opens
  /// by its id. With one tab the page shows that one and no tab strip.
  SettingsPane.tabbed({
    required this.id,
    required this.label,
    required this.tabs,
    this.icon,
    this.badge,
    this.actions,
    this.words = const [],
  }) : assert(tabs.isNotEmpty, 'a page needs a tab to show'),
       builder = tabs.first.builder,
       wide = tabs.any((tab) => tab.wide),
       scrollable = true,
       padding = const EdgeInsets.all(AppSpacing.s16),
       clearsBottom = false,
       perSpace = false,
       headingBuilder = null,
       innerPage = null,
       subPages = const {};

  /// Stable across rebuilds, so the selection survives a pane's own setState,
  /// and the value of `?pane=`: only a page and its own first tab may share one.
  final String id;
  final String label;

  /// Built lazily: a pane that fetches does not fetch until it is looked at,
  /// which is the other half of why this is not one long scroll.
  final WidgetBuilder builder;

  /// Drawn plain, matching every other settings row in this app
  /// ([SpaceSettingsSection], `DevicesSection`, `BlockedSection`): the nav
  /// list is what read as text-and-a-chevron with nothing else beside it.
  final IconData? icon;

  /// A count shown at the trailing edge, for a pane whose interest is how
  /// many things are in it.
  final String? badge;

  /// Mirrors [SettingsScreenScaffold]'s own pair: a pane that scrolls itself
  /// (a paged list) sets false, and the padding is the pane's to override.
  final bool scrollable;
  final EdgeInsets padding;

  /// The content pads the ends of its own lists, so its rows scroll to the pane's edge.
  final bool clearsBottom;

  /// Title bar buttons while this pane is on screen. A page's own stand on
  /// every tab, before the ones of the open tab.
  final List<Widget>? actions;

  /// Kept separately for each Space, which the pane then says by naming this one; see [SettingsSpaceNote].
  final bool perSpace;

  /// A grid or list that wants the wider cap; forms and prose keep the
  /// narrower [kContentColumnMax] so their lines stay readable. One wide tab
  /// makes its whole page wide, so the heading stays put between tabs.
  final bool wide;

  /// Replaces the heading row beside the nav.
  final Widget Function(BuildContext context, VoidCallback? onClose)?
  headingBuilder;

  /// The page the content swapped itself to, null while it shows its own first one.
  final SettingsInnerPage? Function(WidgetRef ref)? innerPage;

  /// The pages a `?page=` value opens, bottom first, keyed by that value.
  final Map<String, List<SettingsSubPage> Function()> subPages;

  /// Other names people search for, old ones included, in lower case. A pane
  /// with none is found by its rows alone.
  final List<String> words;

  final List<SettingsPane> tabs;

  /// Whether `?pane=`[paneId] is this page or one of its tabs.
  bool holds(String? paneId) =>
      paneId == id || tabs.any((tab) => tab.id == paneId);

  /// What is on screen for `?pane=`[paneId]: that tab, else the first one.
  SettingsPane content([String? paneId]) => tabs.isEmpty
      ? this
      : tabs.where((tab) => tab.id == paneId).firstOrNull ?? tabs.first;
}

/// A place inside a pane whose content swaps itself (a channel's permission
/// grid), which the frame names and leads back from.
class SettingsInnerPage {
  const SettingsInnerPage({
    required this.parent,
    required this.title,
    required this.backLabel,
    required this.onBack,
  });

  /// What back leads to, as the breadcrumb beside the nav names it.
  final String parent;
  final String title;
  final String backLabel;

  /// Runs once nothing unsaved is in the way.
  final VoidCallback onBack;
}

/// A run of panes, usually under a heading: `You`, `Safety`.
class SettingsPaneGroup {
  const SettingsPaneGroup({required this.panes, this.label});

  /// Every group carries one. `About slim-m` used to sit under a bare gap on
  /// the theory that naming a group of one is decoration; the owner read the
  /// gap as a section "clearly sectioned off but missing its header", which
  /// is the better reading - the divider already says "new group", and a
  /// group with no name is a question, not a saving. Nullable only so a
  /// caller can still build one without, never the shape the nav ships.
  final String? label;
  final List<SettingsPane> panes;
}
