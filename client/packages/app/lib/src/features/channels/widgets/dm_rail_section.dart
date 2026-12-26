// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The rail's direct messages: the unread and newest few, under a heading that
/// opens all of them. See `providers/dm_list.dart` for which.
library;

import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:slimm_data/data.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../../routing/routes.dart';
import '../../../widgets/pointer_hold.dart';
import '../../members/providers/member_presence.dart' show presenceSeedProvider;
import '../../voice/providers/dm_call_activity.dart';
import '../providers/channel_drafts.dart';
import '../providers/channel_notification_overrides_controller.dart';
import '../providers/dm_list.dart';
import 'channel_grouping.dart' show railDirectMessages;
import 'channel_rail_section_label.dart';
import 'channel_rail_selection_marker.dart';
import 'dm_row.dart';
import 'new_group_dm_sheet.dart';
import 'rail_empty_hint.dart';

/// A DM is stored locally as an ordinary [Channel] under `kind == 'dm'` (see
/// `providers/dms.dart`), so this reads the same channel stream the
/// category sections do, filtered to that one kind. There is still no way to
/// start a new DM with someone else from here directly; that lives on a
/// member's row in [AppMemberPane], which is where a person already is when
/// they decide to message someone.
///
/// Notes, the DM with yourself, is the footer's button and not a row here.
class DirectMessagesSection extends ConsumerStatefulWidget {
  const DirectMessagesSection({
    super.key,
    required this.channels,
    required this.selectedId,
    required this.listed,
  });

  final List<Channel> channels;
  final String? selectedId;

  /// Whether [channels] is the server's answer yet, so an empty one may say so.
  final bool listed;

  @override
  ConsumerState<DirectMessagesSection> createState() =>
      _DirectMessagesSectionState();
}

class _DirectMessagesSectionState extends ConsumerState<DirectMessagesSection> {
  ValueListenable<bool>? _hold;

  /// What was drawn last, which is what a resting pointer keeps.
  List<String> _shown = const [];

  /// The rows as built, reused while nothing in them changed: with "All" a
  /// message in one conversation would otherwise rebuild every other row.
  final _built = <String, (Channel, bool, bool, Widget)>{};

  /// Its row stays listed while it holds the keyboard.
  String? _focused;

  /// Its row stays listed while its menu is open, which would go with it.
  String? _menuOpen;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final hold = PointerHold.of(context);
    if (identical(hold, _hold)) return;
    _hold?.removeListener(_holdChanged);
    _hold = hold?..addListener(_holdChanged);
  }

  @override
  void dispose() {
    _hold?.removeListener(_holdChanged);
    super.dispose();
  }

  void _holdChanged() {
    if (mounted) setState(() {});
  }

  /// Keeps what is below still when rows come or go above the viewport's top.
  void _keepScrollPlace(int rowsBefore, int rowsAfter, double extent) {
    final position = Scrollable.maybeOf(context)?.position;
    final box = context.findRenderObject();
    if (position == null || !position.hasPixels || rowsBefore == 0) return;
    if (box == null || !box.attached || rowsBefore == rowsAfter) return;
    final viewport = RenderAbstractViewport.maybeOf(box);
    if (viewport == null) return;
    final start = viewport.getOffsetToReveal(box, 0).offset;
    if (position.pixels <= start) return;
    final delta = (rowsAfter - rowsBefore) * extent;
    position.correctBy(math.max(delta, -position.pixels));
  }

  @override
  Widget build(BuildContext context) {
    // Seeds every DM peer's presence dot.
    ref.watch(presenceSeedProvider(null));
    final activity = ref.watch(dmActivityProvider);
    final dms = railDirectMessages(widget.channels);
    final rows = ref.watch(railDmRowsControllerProvider);
    // Before the order is known a long list would show the wrong few, so it waits.
    final unordered =
        activity.isLoading &&
        !activity.hasValue &&
        dms.length > (rows == railDmRowsAll ? railDmRows : rows);
    final sorted = unordered
        ? const <Channel>[]
        : sortDmsByActivity(dms, activity.valueOrNull ?? const {});
    final byId = {for (final c in sorted) c.id: c};
    final overrides = ref.watch(channelNotificationOverridesProvider);
    final unread = unreadDmIds(sorted, overrides.overrideFor);
    final calls = ref.watch(
      dmCallActivityProvider.select(
        (m) => ([
          for (final e in m.entries)
            if (e.value) e.key,
        ]..sort()).join(','),
      ),
    );
    final pinned = {
      ?widget.selectedId,
      ?_focused,
      ?_menuOpen,
      ...ref.watch(draftedChannelIdsProvider),
      ...calls.split(','),
    };
    final chosen = selectRailDms(
      [for (final c in sorted) c.id],
      unread: unread,
      pinned: pinned,
      rows: rows,
    );

    final held = (_hold?.value ?? false) && _shown.isNotEmpty;
    final ids = held
        ? heldOrder(
            _shown,
            exists: byId.keys.toSet(),
            additions: [
              for (final c in sorted)
                if (c.id == widget.selectedId) c.id,
            ],
          )
        : [
            for (final c in sorted)
              if (chosen.contains(c.id)) c.id,
          ];
    _keepScrollPlace(_shown.length, ids.length, AppListRow.heightFor(context));
    _shown = ids;

    final shown = ids.toSet();
    _built.removeWhere((id, _) => !shown.contains(id));
    final hiddenUnread = unread.where((id) => !shown.contains(id)).length;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SectionLabel(
          'Direct messages',
          open: (
            onOpen: () => context.push(Routes.directMessages),
            more: ids.length < sorted.length,
            unread: hiddenUnread,
          ),
          trailingBuilder: (revealed, onFocusChange) => SectionAddGlyph(
            revealed: revealed,
            onFocusChange: onFocusChange,
            semanticLabel: 'New group message',
            onPressed: () => showNewGroupDmSheet(context),
          ),
        ),
        // Focus nodes attach in the order rows are first built, which reordering shuffles.
        FocusTraversalGroup(
          policy: OrderedTraversalPolicy(),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (final (i, id) in ids.indexed)
                _ordered(i, ValueKey(id), _rowAt(i, byId[id]!)),
            ],
          ),
        ),
        if (dms.isEmpty && widget.listed)
          const RailEmptyHint('No direct messages yet.', depth: 0),
      ],
    );
  }

  Widget _ordered(int index, Key key, Widget child) => FocusTraversalOrder(
    key: key,
    order: NumericFocusOrder(index.toDouble()),
    child: child,
  );

  Widget _rowAt(int index, Channel channel) {
    final selected = channel.id == widget.selectedId;
    final asksForCall = index < railDmUnreadCap;
    if (_built[channel.id] case (
      final was,
      final wasSelected,
      final asked,
      final row,
    ) when was == channel && wasSelected == selected && asked == asksForCall) {
      return row;
    }
    final row = _row(channel, selected: selected, asksForCall: asksForCall);
    _built[channel.id] = (channel, selected, asksForCall, row);
    return row;
  }

  Widget _row(
    Channel channel, {
    required bool selected,
    required bool asksForCall,
  }) {
    return Focus(
      canRequestFocus: false,
      skipTraversal: true,
      includeSemantics: false,
      onFocusChange: (has) {
        if (has) {
          _focused = channel.id;
        } else if (_focused == channel.id) {
          _focused = null;
        }
      },
      child: SelectionMarkerTarget(
        selected: selected,
        child: DmRow(
          channel: channel,
          selected: selected,
          asksForCall: asksForCall,
          onMenuVisible: (visible) {
            if (visible) {
              _menuOpen = channel.id;
            } else if (_menuOpen == channel.id) {
              _menuOpen = null;
            }
          },
        ),
      ),
    );
  }
}
