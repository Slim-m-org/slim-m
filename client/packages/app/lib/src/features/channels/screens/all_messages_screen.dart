// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Every direct message, newest first, with search over names.
///
/// A routed modalPage (desktop-vs-mobile rule 5): a place with its own list
/// that people return to. It reads the local store, so it works offline.
library;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_data/data.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../../providers/sync_controller.dart';
import '../../../routing/close_screen.dart';
import '../../../routing/routes.dart';
import '../../../widgets/pointer_hold.dart';
import '../../members/providers/member_presence.dart';
import '../providers/channel_notification_overrides_controller.dart';
import '../providers/dm_list.dart';
import '../widgets/dm_row.dart';

class AllMessagesScreen extends ConsumerStatefulWidget {
  const AllMessagesScreen({super.key});

  @override
  ConsumerState<AllMessagesScreen> createState() => _AllMessagesScreenState();
}

class _AllMessagesScreenState extends ConsumerState<AllMessagesScreen> {
  final _query = TextEditingController();
  bool _unreadOnly = false;

  @override
  void dispose() {
    _query.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final channels = ref.watch(dmChannelsProvider);
    final offline =
        displaySyncStatus(
          ref.watch(syncControllerProvider),
          ref.watch(hasFailedSinceLiveProvider),
        ) ==
        SyncStatus.offline;
    return Scaffold(
      key: const ValueKey('all-messages-screen'),
      appBar: AppBar(
        title: const Text('Direct messages'),
        leading: const BackToButton(
          tooltip: 'Close direct messages',
          fallback: Routes.channels,
        ),
      ),
      body: AppContentColumn(
        child: SafeArea(
          top: false,
          child: Column(
            children: [
              _Filters(
                query: _query,
                unreadOnly: _unreadOnly,
                onQueryChanged: () => setState(() {}),
                onUnreadOnly: (value) => setState(() => _unreadOnly = value),
              ),
              if (offline)
                const Padding(
                  padding: EdgeInsets.only(bottom: AppSpacing.s8),
                  child: _OfflineNote(),
                ),
              Expanded(
                child: AppAsyncView(
                  value: AppAsyncState(
                    data: channels.valueOrNull,
                    error: channels.error,
                  ),
                  errorMessage: 'Could not load your direct messages.',
                  onRetry: () => ref.invalidate(dmChannelsProvider),
                  emptyMessage: 'No direct messages yet.',
                  isEmpty: (list) => list.isEmpty,
                  data: (context, list) => PointerHold(
                    child: _Conversations(
                      channels: list,
                      query: _query.text,
                      unreadOnly: _unreadOnly,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _Filters extends StatelessWidget {
  const _Filters({
    required this.query,
    required this.unreadOnly,
    required this.onQueryChanged,
    required this.onUnreadOnly,
  });

  final TextEditingController query;
  final bool unreadOnly;
  final VoidCallback onQueryChanged;
  final ValueChanged<bool> onUnreadOnly;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final touch = AppTouchTargets.of(context);
    final search = AppInput(
      key: const ValueKey('all-messages-search'),
      controller: query,
      size: touch ? AppInputSize.lg : AppInputSize.md,
      // A phone's keyboard would cover half the list before anything was asked.
      autofocus: !touch,
      placeholder: 'Search names',
      semanticLabel: 'Search direct messages by name',
      icon: Icon(
        AppIcons.search,
        size: AppSizes.icon16,
        color: tokens.textSecondary,
      ),
      onChanged: (_) => onQueryChanged(),
    );
    final which = AppSegmentedControl.inline(
      semanticLabel: 'Which conversations',
      options: const [
        AppSegmentedOption(label: 'All'),
        AppSegmentedOption(label: 'Unread'),
      ],
      selectedIndex: unreadOnly ? 1 : 0,
      onSegmentSelected: (i) => onUnreadOnly(i == 1),
    );
    return Padding(
      padding: const EdgeInsets.all(AppSpacing.s12),
      child: LayoutBuilder(
        // One line where it fits: a turned phone has little height for the list.
        builder: (context, constraints) =>
            constraints.maxWidth >=
                MediaQuery.textScalerOf(context).scale(_oneLineWidth)
            ? Row(
                spacing: AppSpacing.s8,
                children: [
                  Expanded(child: search),
                  which,
                ],
              )
            : Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                spacing: AppSpacing.s8,
                children: [search, which],
              ),
      ),
    );
  }
}

/// The least width the search field and the filter share a line in.
const double _oneLineWidth = 480;

class _OfflineNote extends StatelessWidget {
  const _OfflineNote();

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    return Text(
      'Offline. Showing what is saved on this device.',
      style: AppText.caption.copyWith(color: tokens.textSecondary),
    );
  }
}

class _Conversations extends ConsumerStatefulWidget {
  const _Conversations({
    required this.channels,
    required this.query,
    required this.unreadOnly,
  });

  final List<Channel> channels;
  final String query;
  final bool unreadOnly;

  @override
  ConsumerState<_Conversations> createState() => _ConversationsState();
}

class _ConversationsState extends ConsumerState<_Conversations> {
  ValueListenable<bool>? _hold;
  List<String> _shown = const [];

  /// What [_shown] was filtered by; a changed filter is never held.
  (String, bool)? _filter;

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

  /// Name, nickname or group name, and the peer's username where the roster knows it.
  bool _matches(Channel channel, String query, Map<String, String> usernames) =>
      query.isEmpty ||
      api.foldMarks(channel.name).contains(query) ||
      (usernames[channel.dmParticipantId]?.contains(query) ?? false);

  @override
  Widget build(BuildContext context) {
    ref.watch(presenceSeedProvider(null));
    final activity = ref.watch(dmActivityProvider);
    if (activity.isLoading && !activity.hasValue) {
      return const SizedBox.shrink();
    }
    final sorted = sortDmsByActivity(
      widget.channels,
      activity.valueOrNull ?? const {},
    );
    final overrides = ref.watch(channelNotificationOverridesProvider);
    final unread = widget.unreadOnly
        ? unreadDmIds(sorted, overrides.overrideFor)
        : const <String>{};
    final query = api.foldMarks(widget.query.trim());
    final usernames = {
      for (final m
          in ref.watch(membersProvider).valueOrNull ??
              const <api.UserProfile>[])
        m.id: m.username.toLowerCase(),
    };
    final matches = [
      for (final c in sorted)
        if ((!widget.unreadOnly || unread.contains(c.id)) &&
            _matches(c, query, usernames))
          c.id,
    ];

    final filter = (query, widget.unreadOnly);
    final held =
        (_hold?.value ?? false) && _shown.isNotEmpty && _filter == filter;
    final byId = {for (final c in sorted) c.id: c};
    // A held row stays even once read, so the Unread list does not close up under a finger.
    final ids = held
        ? heldOrder(_shown, exists: byId.keys.toSet(), additions: matches)
        : matches;
    _shown = ids;
    _filter = filter;

    if (ids.isEmpty) {
      return _NoMatch(
        query.isEmpty ? 'Nothing unread.' : 'No conversation matches.',
      );
    }
    final indexById = {for (final (i, id) in ids.indexed) id: i};
    return ListView.builder(
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.s8,
        vertical: AppSpacing.s4,
      ),
      itemExtent: AppListRow.heightFor(context),
      itemCount: ids.length,
      // Keeps a row's state, the keyboard included, when the order changes.
      findChildIndexCallback: (key) =>
          indexById[(key as ValueKey<String>).value],
      itemBuilder: (context, i) =>
          DmRow(key: ValueKey(ids[i]), channel: byId[ids[i]]!, selected: false),
    );
  }
}

class _NoMatch extends StatelessWidget {
  const _NoMatch(this.text);

  final String text;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    return Align(
      alignment: Alignment.topCenter,
      child: Padding(
        padding: const EdgeInsets.all(AppSpacing.s24),
        child: Text(
          text,
          style: AppText.body.copyWith(color: tokens.textSecondary),
        ),
      ),
    );
  }
}
