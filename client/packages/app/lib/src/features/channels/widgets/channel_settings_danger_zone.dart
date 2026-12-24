// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Channel settings' danger zone: `DELETE /channels/{id}`, with the same
/// confirm-then-delete flow the old `manage_channel_sheet` carried before
/// `channel_settings_screen.dart` replaced it, plus the row menu's direct
/// delete, which asks the same question.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_data/data.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../../api_failure.dart';
import '../../../routing/close_screen.dart';
import '../../../routing/routes.dart';
import '../../../widgets/menu_outcome.dart';
import '../../../widgets/confirm_dialog.dart';
import '../../../widgets/run_guarded.dart';
import '../../settings/widgets/settings_danger_card.dart';
import '../providers/channel_actions.dart';

const _deleteChannelAction = 'delete the channel';

/// What a channel is called to those who manage it.
String channelNoun(Channel channel) =>
    channel.privateUnder == null ? 'channel' : 'thread';

Future<bool> _confirmChannelDeletion(BuildContext context, Channel channel) =>
    confirmDangerousAction(
      context,
      title: 'Delete "${channel.name}"?',
      message:
          'This deletes the ${channelNoun(channel)} and its message history '
          'for everyone in the Space. This cannot be undone.',
      confirmLabel: 'Delete permanently',
      cancelLabel: 'Keep ${channelNoun(channel)}',
    );

/// The row menu's delete; the menu has closed before the request answers, so
/// a snackbar carries a failure, as `confirmAndDeleteCategory` does.
Future<void> confirmAndDeleteChannel(
  BuildContext context,
  ProviderContainer container,
  Channel channel, {
  required bool wasOpen,
}) async {
  if (!await _confirmChannelDeletion(context, channel)) return;
  if (!context.mounted) return;
  final router = GoRouter.of(context);
  final failure = await runGuarded(
    whatFailed: _deleteChannelAction,
    action: () => container.read(channelActionsProvider).delete(channel.id),
  );
  if (failure == null) {
    // The view behind the menu may still show a channel that no longer exists.
    if (wasOpen) router.go(Routes.channels);
  } else if (context.mounted) {
    showMenuFailure(context, failure);
  }
}

class ChannelDangerZoneSection extends ConsumerStatefulWidget {
  const ChannelDangerZoneSection({
    super.key,
    required this.channel,
    required this.wasOpen,
    this.leadingRows = const [],
  });

  final Channel channel;

  /// Other irreversible actions for this channel, shown above Delete.
  final List<Widget> leadingRows;

  /// Whether this channel was the one open behind the row whose kebab
  /// reached this screen - captured at that point rather than here; see
  /// `ChannelSettingsRouteArgs`'s own doc for why.
  final bool wasOpen;

  @override
  ConsumerState<ChannelDangerZoneSection> createState() =>
      _ChannelDangerZoneSectionState();
}

class _ChannelDangerZoneSectionState
    extends ConsumerState<ChannelDangerZoneSection> {
  bool _deleting = false;
  String? _error;

  Future<void> _confirmDelete() async {
    if (await _confirmChannelDeletion(context, widget.channel)) {
      await _delete();
    }
  }

  Future<void> _delete() async {
    setState(() {
      _deleting = true;
      _error = null;
    });
    final router = GoRouter.of(context);
    try {
      await ref.read(channelActionsProvider).delete(widget.channel.id);
      if (!mounted) return;
      closeScreen(context, Routes.channels);
      // The view behind this screen may still show a channel that no longer exists.
      if (widget.wasOpen) router.go(Routes.channels);
    } on api.ConflictException catch (error, stack) {
      api.reportFailure(api.LogTag.ui, _deleteChannelAction, error, stack);
      // The server's wording is accurate but terse; this feature wants a full sentence.
      if (mounted) {
        setState(
          () => _error =
              'This is the last channel here. Create another channel '
              'before deleting this one.',
        );
      }
    } on api.ApiException catch (e, stack) {
      api.reportFailure(api.LogTag.ui, _deleteChannelAction, e, stack);
      if (mounted) {
        setState(() => _error = describeApiFailure(_deleteChannelAction, e));
      }
    } finally {
      // Any escape, not just the two catches, must not wedge "Deleting..." on.
      if (mounted) setState(() => _deleting = false);
    }
  }

  @override
  Widget build(BuildContext context) => SettingsDangerCard(
    title: 'Danger zone',
    leadingRows: widget.leadingRows,
    message:
        'Deletes the ${channelNoun(widget.channel)} and its message history '
        'for everyone.',
    action: AppButton(
      label: _deleting
          ? 'Deleting...'
          : 'Delete ${channelNoun(widget.channel)}...',
      variant: AppButtonVariant.danger,
      size: AppButtonSize.sm,
      disabled: _deleting,
      onPressed: _confirmDelete,
    ),
    error: _error == null
        ? null
        : AppErrorState(
            message: _error!,
            onDismiss: () => setState(() => _error = null),
          ),
  );
}
