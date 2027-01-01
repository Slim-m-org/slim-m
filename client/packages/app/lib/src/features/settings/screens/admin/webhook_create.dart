// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Creating a webhook: the channel it posts to and its label. The URL goes to
/// the Webhooks pane, which shows it once.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_data/data.dart' show Channel;
import 'package:slimm_design_system/design_system.dart';

import '../../../../action_labels.dart';
import '../../../../providers/admin_providers.dart';
import '../../../../providers/providers.dart';
import '../../../../widgets/labeled_field.dart';
import '../../../../widgets/run_guarded.dart';
import '../../providers/secret_reveal.dart';
import '../../widgets/admin/overwrite_target_picker_sheets.dart';
import '../../widgets/settings_create_button.dart';

/// The Webhooks pane's one create button, in its title bar.
class WebhookCreateButton extends ConsumerWidget {
  const WebhookCreateButton({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) => SettingsCreateButton(
    label: ActionLabels.createWebhook,
    // A pending reveal is the only copy of the last URL, so a second create waits for it.
    onPressed: ref.watch(webhookSecretRevealProvider) == null
        ? () => unawaited(showCreateWebhookSheet(context))
        : null,
  );
}

Future<void> showCreateWebhookSheet(BuildContext context) =>
    showAppSheet<void>(context, builder: (_) => const _CreateWebhookSheet());

class _CreateWebhookSheet extends ConsumerStatefulWidget {
  const _CreateWebhookSheet();

  @override
  ConsumerState<_CreateWebhookSheet> createState() =>
      _CreateWebhookSheetState();
}

class _CreateWebhookSheetState extends ConsumerState<_CreateWebhookSheet>
    with GuardedActionState<_CreateWebhookSheet> {
  final _label = TextEditingController();
  Channel? _channel;
  bool _busy = false;

  @override
  void dispose() {
    _label.dispose();
    super.dispose();
  }

  bool get _ready =>
      !_busy && _channel != null && _label.text.trim().isNotEmpty;

  Future<void> _pickChannel() async {
    final store = await ref.read(storeProvider.future);
    final channels = await store.allChannels();
    if (!mounted) return;
    final picked = await showAppSheet<Channel>(
      context,
      builder: (context) => ChannelPickerSheet(channels: channels),
    );
    if (picked == null || !mounted) return;
    setState(() => _channel = picked);
  }

  Future<void> _create() async {
    final channel = _channel;
    if (!_ready || channel == null) return;
    setState(() => _busy = true);
    clearActionError();
    api.NewWebhook? created;
    final label = _label.text.trim();
    final container = ProviderScope.containerOf(context, listen: false);
    await guard(
      whatFailed: 'create the webhook',
      action: () async {
        created = await container
            .read(apiProvider)
            .createWebhook(channel.id, label);
      },
    );
    if (created case final made?) {
      revealWebhookSecret(container, made);
      container.invalidate(webhooksProvider);
    }
    if (!mounted) return;
    if (created != null) return dismissAppSheet<void>(context);
    setState(() => _busy = false);
  }

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(
      AppSpacing.s16,
      0,
      AppSpacing.s16,
      AppSpacing.s16,
    ),
    child: Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: AppSpacing.s12,
      children: [
        const AppSheetHeader(
          ActionLabels.createWebhook,
          padding: EdgeInsets.zero,
        ),
        LabeledField(
          label: 'Channel',
          child: Align(
            alignment: Alignment.centerLeft,
            child: AppButton(
              label: _channel?.name ?? 'Choose a channel',
              variant: AppButtonVariant.secondary,
              icon: AppIcons.hash,
              onPressed: _pickChannel,
            ),
          ),
        ),
        LabeledField(
          label: 'Label',
          helper: 'Shown in this list and beside its posts.',
          child: AppInput(
            maxLength: api.InputLimits.name,
            controller: _label,
            semanticLabel: 'Webhook label',
            onChanged: (_) => setState(() {}),
            onSubmitted: (_) => _create(),
          ),
        ),
        if (actionError case final error?)
          AppErrorState(message: error, onDismiss: clearActionError),
        AppButton(
          label: _busy ? 'Creating...' : ActionLabels.createWebhook,
          variant: AppButtonVariant.primary,
          full: true,
          disabled: !_ready,
          onPressed: _create,
        ),
      ],
    ),
  );
}
