// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The rail's direct messages: the unread and newest few, and one row to the
/// rest. See `providers/dm_list.dart` for which.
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
  bool _more = false;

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
    // Before the order is known a long list would show the wrong few, so it waits.
    final unordered =
        activity.isLoading && !activity.hasValue && dms.length > railDmRows;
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
    final more = held ? _more : ids.length < sorted.length;
    final extent = AppListRow.heightFor(context);
    _keepScrollPlace(
      _shown.length + (_more ? 1 : 0),
      ids.length + (more ? 1 : 0),
      extent,
    );
    _shown = ids;
    _more = more;

    final shown = ids.toSet();
    final others = sorted.length - ids.length;
    final otherUnread = unread.where((id) => !shown.contains(id)).length;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SectionLabel(
          'Direct messages',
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
                _ordered(i, ValueKey(id), _row(byId[id]!)),
              if (more)
                _ordered(
                  ids.length,
                  const ValueKey('all-messages-row'),
                  _AllMessagesRow(others: others, unread: otherUnread),
                ),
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

  Widget _row(Channel channel) {
    final selected = channel.id == widget.selectedId;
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

/// The width of the label and the longest count; large text in a narrow rail
/// drops the count rather than cut "All messages" to two letters.
const double _countedText = 146;

/// The way to every conversation the rail leaves out.
class _AllMessagesRow extends StatelessWidget {
  const _AllMessagesRow({required this.others, required this.unread});

  final int others;

  /// Unread ones among [others], past the rail's cap.
  final int unread;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final count = unread > 0 ? '$unread unread' : '$others more';
    AppListRow row({required bool counted}) => AppListRow(
      label: 'All messages',
      unread: unread > 0,
      stateDescription: unread > 0
          ? '$others more, $unread unread'
          : '$others more',
      leading: SizedBox(
        width: AppAvatarSize.s28,
        child: Icon(
          AppIcons.chat,
          size: AppSizes.icon16,
          color: tokens.textSecondary,
        ),
      ),
      trailing: !counted
          ? null
          : ExcludeSemantics(
              child: Text(
                count,
                style: AppText.caption.copyWith(color: tokens.textSecondary),
              ),
            ),
      onTap: () => context.push(Routes.directMessages),
    );
    final needed = 60 + MediaQuery.textScalerOf(context).scale(_countedText);
    return LayoutBuilder(
      builder: (context, box) => row(counted: box.maxWidth >= needed),
    );
  }
}
