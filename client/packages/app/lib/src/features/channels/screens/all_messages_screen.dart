// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Every direct message, newest first: who wrote last, what and when, and what
/// is unread, with search over names.
///
/// A routed modalPage (desktop-vs-mobile rule 5): a place with its own list
/// that people return to. It reads the local store, so it works offline.
library;

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_data/data.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../../sync/providers/sync_failure.dart';
import '../../../sync/providers/shown_sync_status.dart';
import '../../../routing/call_press.dart';
import '../../../routing/breakpoints.dart';
import '../../../widgets/connect_stall_watcher.dart';
import '../../../routing/close_screen.dart';
import '../../../routing/routes.dart';
import '../../../widgets/pointer_hold.dart';
import '../../members/providers/member_presence.dart';
import '../../palette/widgets/command_palette.dart';
import '../../settings/widgets/settings_empty.dart';
import '../providers/channel_notification_overrides_controller.dart';
import '../providers/dm_list.dart';
import '../widgets/conversation_row.dart';
import '../widgets/new_group_dm_sheet.dart';

class AllMessagesScreen extends ConsumerStatefulWidget {
  const AllMessagesScreen({super.key});

  @override
  ConsumerState<AllMessagesScreen> createState() => _AllMessagesScreenState();
}

class _AllMessagesScreenState extends ConsumerState<AllMessagesScreen> {
  final _query = TextEditingController();
  final _list = GlobalKey<_ConversationsState>();
  bool _unreadOnly = false;

  @override
  void dispose() {
    _query.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final channels = ref.watch(dmChannelsProvider);
    // Over a wide home the rail says it; opened by a notification there is no home behind this.
    final offline =
        !(LayoutClass.of(context).showsBothPanes && context.canPop()) &&
        ref.watch(saysOfflineProvider);
    final page = Scaffold(
      key: const ValueKey('all-messages-screen'),
      appBar: AppBar(
        title: const Text('Direct messages'),
        leading: const BackToButton(
          tooltip: 'Close direct messages',
          fallback: Routes.channels,
        ),
        actions: [
          AppIconButton(
            key: const ValueKey('all-messages-new'),
            icon: AppIcons.newMessage,
            semanticLabel: 'New message',
            tooltip: 'New message',
            onPressed: () => unawaited(showNewConversationSheet(context)),
          ),
          const SizedBox(width: AppSpacing.s12),
        ],
      ),
      body: AppContentColumn(
        child: SafeArea(
          top: false,
          child: Column(
            children: [
              if (channels.valueOrNull?.isNotEmpty ?? true)
                _Filters(
                  query: _query,
                  unreadOnly: _unreadOnly,
                  onQueryChanged: () => setState(() {}),
                  onUnreadOnly: (value) => setState(() => _unreadOnly = value),
                  onSubmitted: _openFirst,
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
                  data: (context, list) => list.isEmpty
                      ? _Nothing(
                          icon: AppIcons.chat,
                          title: 'No conversations yet',
                          detail: 'Write to one person, or start a group.',
                          action: 'New message',
                          onAction: () =>
                              unawaited(showNewConversationSheet(context)),
                        )
                      : PointerHold(
                          child: _Conversations(
                            key: _list,
                            channels: list,
                            query: _query.text,
                            unreadOnly: _unreadOnly,
                            onShowAll: () =>
                                setState(() => _unreadOnly = false),
                          ),
                        ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
    return ConnectStallWatcher(child: page);
  }

  /// Enter in the search opens the first hit, so a name and Enter is enough.
  void _openFirst() {
    final first = _list.currentState?.firstShown;
    if (_query.text.trim().isEmpty || first == null) return;
    context.go(Routes.channel(first), extra: CallPress());
  }
}

class _Filters extends StatelessWidget {
  const _Filters({
    required this.query,
    required this.unreadOnly,
    required this.onQueryChanged,
    required this.onUnreadOnly,
    required this.onSubmitted,
  });

  final TextEditingController query;
  final bool unreadOnly;
  final VoidCallback onQueryChanged;
  final ValueChanged<bool> onUnreadOnly;
  final VoidCallback onSubmitted;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final touch = AppTouchTargets.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.s16,
        AppSpacing.s4,
        AppSpacing.s12,
        AppSpacing.s8,
      ),
      child: Row(
        spacing: AppSpacing.s4,
        children: [
          Expanded(
            child: AppInput(
              key: const ValueKey('all-messages-search'),
              controller: query,
              quiet: true,
              size: touch ? AppInputSize.lg : AppInputSize.md,
              // A phone's keyboard would cover half the list before anything was asked.
              autofocus: !touch,
              placeholder: 'Search names',
              semanticLabel: 'Search direct messages by name',
              textInputAction: TextInputAction.go,
              icon: Icon(
                AppIcons.search,
                size: AppSizes.icon16,
                color: tokens.textSecondary,
              ),
              onChanged: (_) => onQueryChanged(),
              onSubmitted: (_) => onSubmitted(),
            ),
          ),
          AppIconButton(
            key: const ValueKey('all-messages-unread'),
            icon: AppIcons.filter,
            semanticLabel: 'Unread only',
            tooltip: unreadOnly ? 'Show all' : 'Unread only',
            excludeTooltipFromSemantics: true,
            active: unreadOnly,
            onPressed: () => onUnreadOnly(!unreadOnly),
          ),
        ],
      ),
    );
  }
}

class _OfflineNote extends StatelessWidget {
  const _OfflineNote();

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    return Text(
      offlineWithStoredSentence,
      style: AppText.caption.copyWith(color: tokens.textSecondary),
    );
  }
}

class _Conversations extends ConsumerStatefulWidget {
  const _Conversations({
    super.key,
    required this.channels,
    required this.query,
    required this.unreadOnly,
    required this.onShowAll,
  });

  final List<Channel> channels;
  final String query;
  final bool unreadOnly;
  final VoidCallback onShowAll;

  @override
  ConsumerState<_Conversations> createState() => _ConversationsState();
}

class _ConversationsState extends ConsumerState<_Conversations> {
  ValueListenable<bool>? _hold;
  List<String> _shown = const [];

  String? get firstShown => _shown.firstOrNull;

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
      api.nameMatches(query, [
        channel.name,
        usernames[channel.dmParticipantId],
      ]);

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
    final query = widget.query.trim();
    final usernames = {
      for (final m
          in ref.watch(membersProvider).valueOrNull ??
              const <api.UserProfile>[])
        m.id: m.username,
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

    if (ids.isEmpty) return _nothing(context);
    final indexById = {for (final (i, id) in ids.indexed) id: i};
    return ListView.builder(
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.s8,
        vertical: AppSpacing.s4,
      ),
      itemExtent: ConversationRow.heightFor(context),
      itemCount: ids.length,
      // Keeps a row's state, the keyboard included, when the order changes.
      findChildIndexCallback: (key) =>
          indexById[(key as ValueKey<String>).value],
      itemBuilder: (context, i) =>
          ConversationRow(key: ValueKey(ids[i]), channel: byId[ids[i]]!),
    );
  }

  Widget _nothing(BuildContext context) {
    final typed = widget.query.trim();
    if (typed.isEmpty) {
      return _Nothing(
        icon: AppIcons.check,
        title: 'Nothing unread',
        action: 'Show all',
        onAction: widget.onShowAll,
      );
    }
    return _Nothing(
      icon: AppIcons.search,
      title: widget.unreadOnly
          ? 'Nobody unread matches'
          : 'No conversation matches',
      detail: 'Only names are searched here.',
      action: 'Search messages',
      onAction: () => unawaited(openCommandPalette(context, text: typed)),
    );
  }
}

/// Why the list is empty, and the one way on from there.
class _Nothing extends StatelessWidget {
  const _Nothing({
    required this.icon,
    required this.title,
    required this.action,
    required this.onAction,
    this.detail,
  });

  final IconData icon;
  final String title;
  final String? detail;
  final String action;
  final VoidCallback onAction;

  @override
  Widget build(BuildContext context) => Align(
    alignment: Alignment.topCenter,
    child: SingleChildScrollView(
      child: SettingsEmptyState(
        icon: icon,
        title: title,
        detail: detail,
        action: AppButton(
          label: action,
          variant: AppButtonVariant.secondary,
          onPressed: onAction,
        ),
      ),
    ),
  );
}
