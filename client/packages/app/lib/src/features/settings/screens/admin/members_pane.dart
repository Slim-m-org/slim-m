// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Every member of the Space, to find one and open their card: by name, or by
/// how long they have been away.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart';

import '../../../../widgets/load_error_block.dart';
import '../../../members/providers/member_presence.dart' show membersProvider;
import '../../../members/widgets/member_profile_show.dart';
import '../../../palette/widgets/command_palette_items.dart'
    show memberMatchReason, memberMatchesQuery;
import '../../providers/last_online.dart';
import '../../widgets/settings_empty.dart';
import '../../widgets/settings_filter_field.dart';
import '../../widgets/settings_lazy_card.dart';
import '../../widgets/settings_segmented_row.dart';
import '../../widgets/settings_select_row.dart';
import '../../widgets/settings_sub_pages.dart';
import 'role_holder_avatar.dart';

class MembersPane extends ConsumerStatefulWidget {
  const MembersPane({super.key});

  @override
  ConsumerState<MembersPane> createState() => _MembersPaneState();
}

class _MembersPaneState extends ConsumerState<MembersPane> {
  final _search = TextEditingController();
  MemberOrder _order = MemberOrder.longestAway;

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final members = ref.watch(membersProvider);
    final lastOnline = ref.watch(memberLastOnlineProvider);
    final hasAnswer = lastOnline.hasValue || lastOnline.hasError;
    return AppAsyncView<List<api.UserProfile>>(
      value: AppAsyncState(
        // Rows wait for their order, so a click never lands on one about to move.
        data: hasAnswer ? members.valueOrNull : null,
        error: members.error,
      ),
      fromTop: 0,
      errorMessage: 'Could not load members.',
      onRetry: () => ref.invalidate(membersProvider),
      data: (context, list) => _list(context, list, lastOnline.valueOrNull),
    );
  }

  Widget _list(
    BuildContext context,
    List<api.UserProfile> members,
    Map<String, int>? lastOnline,
  ) {
    final query = _search.text.trim();
    final shown = [
      for (final member in membersInOrder(members, lastOnline ?? {}, _order))
        if (memberMatchesQuery(member, query)) member,
    ];
    final leading = [
      if (lastOnline == null)
        LoadErrorBlock(
          message: 'Could not load when members were last online.',
          onRetry: () => ref.invalidate(memberLastOnlineProvider),
        )
      else
        _orderRow(),
      if (shown.isEmpty)
        const SettingsEmptyState(
          icon: AppIcons.search,
          title: 'Nobody matches',
          detail: 'Try another name.',
        ),
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SettingsFilterField(
          controller: _search,
          label: 'Search members',
          onChanged: (_) => setState(() {}),
        ),
        const SizedBox(height: AppSpacing.s16),
        Expanded(
          child: CustomScrollView(
            key: const Key('members-list'),
            slivers: [
              SliverSettingsCard(
                itemCount: leading.length + shown.length,
                itemBuilder: (context, i) => i < leading.length
                    ? leading[i]
                    : _row(shown[i - leading.length], lastOnline, query),
              ),
              SliverToBoxAdapter(
                child: SizedBox(
                  height: SettingsSubPages.bottomInsetOf(context),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _row(
    api.UserProfile member,
    Map<String, int>? lastOnline,
    String query,
  ) => _MemberRow(
    key: ValueKey(member.id),
    member: member,
    detail: [
      if (lastOnline != null) lastOnlineLabel(lastOnline[member.id]),
      if (memberMatchReason(member, query) case final reason?)
        '${reason.label} ${reason.value}',
    ].join(' · '),
  );

  Widget _orderRow() => SettingsSegmentedRow<MemberOrder>(
    label: 'Order',
    description: 'People who hide being online show here too.',
    value: _order,
    choices: const [
      SettingsChoice(value: MemberOrder.name, label: 'Name'),
      SettingsChoice(value: MemberOrder.longestAway, label: 'Longest away'),
      SettingsChoice(value: MemberOrder.mostRecent, label: 'Most recent'),
    ],
    onChanged: (order) => setState(() => _order = order),
  );
}

class _MemberRow extends StatefulWidget {
  const _MemberRow({super.key, required this.member, required this.detail});

  final api.UserProfile member;
  final String detail;

  @override
  State<_MemberRow> createState() => _MemberRowState();
}

class _MemberRowState extends State<_MemberRow> {
  /// The card opens at the row's end; beside a row this wide there is no room.
  final _chevron = GlobalKey();

  @override
  Widget build(BuildContext context) => AppListRow(
    leading: roleHolderAvatar(context, widget.member, size: AppAvatarSize.s32),
    label: widget.member.displayName,
    subtitle: widget.detail.isEmpty ? null : widget.detail,
    height: AppSizes.rowTouch,
    trailing: Icon(
      AppIcons.chevronRight,
      key: _chevron,
      size: AppSizes.icon16,
      color: Theme.of(context).extension<AppTokens>()!.textSecondary,
    ),
    onTap: () => unawaited(
      showMemberProfile(_chevron.currentContext!, profile: widget.member),
    ),
  );
}
