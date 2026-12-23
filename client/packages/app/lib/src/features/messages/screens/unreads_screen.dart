// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Unreads: every channel and DM with something new, each with its new
/// messages inline, to read through and mark done one by one or all at once.
///
/// A routed modalPage (desktop-vs-mobile rule 5): people come back to it and
/// it holds a list of its own. It reads the inbox's list, so what counts as
/// unread (mentions first, muted channels left out) is decided once.
library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../../routing/close_screen.dart';
import '../../../routing/routes.dart';
import '../../../widgets/run_guarded.dart';
import '../providers/inbox.dart';
import '../providers/repost_checker.dart';
import '../widgets/mark_read_action.dart';
import '../widgets/unread_section.dart';

/// Marks the "Mark all read" button.
const unreadsMarkAllKey = Key('unreads_mark_all');

class UnreadsScreen extends ConsumerStatefulWidget {
  const UnreadsScreen({super.key});

  @override
  ConsumerState<UnreadsScreen> createState() => _UnreadsScreenState();
}

class _UnreadsScreenState extends ConsumerState<UnreadsScreen>
    with GuardedActionState<UnreadsScreen> {
  bool _busy = false;

  Future<void> _markRead(List<String> ids, String whatFailed) async {
    if (_busy || ids.isEmpty) return;
    final container = ProviderScope.containerOf(context, listen: false);
    setState(() => _busy = true);
    await guard(
      whatFailed: whatFailed,
      action: () => markChannelsRead(container, ids),
    );
    if (mounted) setState(() => _busy = false);
  }

  Future<void> _markAllRead() async {
    if (_busy) return;
    final container = ProviderScope.containerOf(context, listen: false);
    setState(() => _busy = true);
    await guard(
      whatFailed: 'mark everything read',
      action: () async => markChannelsRead(
        container,
        await container.refresh(inboxUnreadIdsProvider.future),
      ),
    );
    if (mounted) setState(() => _busy = false);
  }

  void _markFirstDone(List<InboxEntry> entries) {
    if (entries.isEmpty) return;
    _markRead([entries.first.channel.id], 'mark this conversation read');
  }

  @override
  Widget build(BuildContext context) {
    ref.watch(inboxRepostCheckProvider);
    final inbox = ref.watch(inboxProvider);
    final entries = inbox.valueOrNull ?? const <InboxEntry>[];
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.keyN, shift: true): () =>
            _markFirstDone(entries),
      },
      child: Focus(
        autofocus: true,
        child: Scaffold(
          appBar: AppBar(
            title: const Text('Unreads'),
            leading: const BackToButton(
              tooltip: 'Close Unreads',
              fallback: Routes.channels,
            ),
            actions: [
              AppButton(
                key: unreadsMarkAllKey,
                label: 'Mark all read',
                variant: AppButtonVariant.ghost,
                icon: AppIcons.check,
                onPressed: entries.isEmpty || _busy ? null : _markAllRead,
              ),
            ],
          ),
          body: AppContentColumn(
            child: SafeArea(
              top: false,
              child: Column(
                children: [
                  if (actionError case final error?)
                    Padding(
                      padding: const EdgeInsets.all(AppSpacing.s16),
                      child: AppErrorState(
                        message: error,
                        onDismiss: clearActionError,
                      ),
                    ),
                  Expanded(
                    child: AppAsyncView(
                      value: AppAsyncState(
                        data: inbox.valueOrNull,
                        error: inbox.error,
                      ),
                      errorMessage: 'Could not load your unreads.',
                      onRetry: () => ref.invalidate(inboxProvider),
                      emptyMessage: 'You are all caught up.',
                      isEmpty: (list) => list.isEmpty,
                      data: (context, list) => ListView.builder(
                        padding: const EdgeInsets.symmetric(
                          vertical: AppSpacing.s8,
                        ),
                        itemCount: list.length,
                        itemBuilder: (context, i) => UnreadSection(
                          key: ValueKey(list[i].channel.id),
                          entry: list[i],
                          current: i == 0,
                          busy: _busy,
                          onDone: () => _markRead([
                            list[i].channel.id,
                          ], 'mark this conversation read'),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
