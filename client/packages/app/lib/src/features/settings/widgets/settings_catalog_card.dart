// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The card a Space's own uploads are listed in, custom emoji and soundboard
/// clips alike: a title with a count beside it, then the rows.
library;

import 'package:flutter/material.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../../widgets/sheet_item_list.dart';
import 'settings_card_count.dart';
import 'settings_section_header.dart';

/// Every row is in one list bounded to part of the window, so a long catalog
/// only builds the rows on screen and the page around it stays put; a small
/// capped catalog passes [bounded] false and scrolls with the page instead.
class SettingsCatalogCard extends StatelessWidget {
  const SettingsCatalogCard({
    super.key,
    required this.title,
    required this.itemCount,
    required this.itemBuilder,
    required this.empty,
    this.count,
    this.above = const [],
    this.listKey,
    this.bounded = true,
  });

  final String title;

  /// Beside the title, such as "14 of 48"; null shows none.
  final String? count;

  /// Between the title and the rows, such as an upload that failed.
  final List<Widget> above;

  final int itemCount;
  final IndexedWidgetBuilder itemBuilder;

  /// Shown in place of the rows when [itemCount] is zero.
  final Widget empty;

  /// Marks the list's bounding box, for a test that measures it.
  final Key? listKey;

  /// False lays out every row, for a catalog with a small hard cap, so the
  /// card never stops short of the page with a row cut in half.
  final bool bounded;

  @override
  Widget build(BuildContext context) {
    final count = this.count;
    return SettingsSectionCard(
      title: title,
      trailing: count == null ? null : SettingsCardCount(count),
      children: [
        ...above,
        if (itemCount == 0)
          empty
        else if (!bounded)
          Padding(
            key: listKey,
            padding: _listPadding,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (var i = 0; i < itemCount; i++) itemBuilder(context, i),
              ],
            ),
          )
        else
          ConstrainedBox(
            key: listKey,
            constraints: BoxConstraints(
              maxHeight: MediaQuery.sizeOf(context).height * 0.6,
            ),
            child: SheetItemList(
              padding: _listPadding,
              itemCount: itemCount,
              itemBuilder: itemBuilder,
            ),
          ),
      ],
    );
  }
}

/// The same 8 between the card's edge and its first or last button as between two dense rows' buttons.
const _listPadding = EdgeInsets.symmetric(vertical: AppSpacing.s4);
