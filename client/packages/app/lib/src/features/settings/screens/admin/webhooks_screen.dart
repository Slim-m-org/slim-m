// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Minting, listing, renaming, rotating and revoking webhooks. See
/// `docs/decisions/0030-incoming-webhooks.md`.
///
/// The delivery URL is shown once, here, and unrecoverable afterwards -
/// mirroring `bots_screen.dart`'s token reveal.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_data/data.dart' show Channel;
import 'package:slimm_design_system/design_system.dart';

import '../../../members/providers/avatar_subject.dart';
import '../../../../format.dart';
import '../../../../providers/admin_providers.dart';
import '../../../../providers/providers.dart';
import '../../../../routing/routes.dart';
import '../../../../widgets/confirm_dialog.dart';
import '../../../../widgets/labeled_field.dart';
import '../../../../widgets/name_sheet.dart';
import '../../../../widgets/run_guarded.dart';
import '../../../members/widgets/avatar_photo_menu.dart';
import '../../../members/widgets/avatar_pick.dart';
import '../../../members/widgets/user_avatar.dart';
import '../../providers/secret_reveal.dart';
import '../../widgets/settings_detail_row.dart';
import '../../widgets/settings_empty.dart';
import '../../widgets/settings_secret_reveal.dart';
import '../../widgets/settings_section_header.dart';
import '../settings_screen_scaffold.dart';
import '../../widgets/admin/overwrite_target_picker_sheets.dart';
import '../../../../action_labels.dart';

class WebhooksScreen extends StatelessWidget {
  const WebhooksScreen({super.key});

  @override
  Widget build(BuildContext context) => const SettingsScreenScaffold(
    title: 'Webhooks',
    backTooltip: 'Back to Space settings',
    backFallback: Routes.spaceSettings,
    child: WebhooksPane(),
  );
}

class WebhooksPane extends ConsumerStatefulWidget {
  const WebhooksPane({super.key});

  @override
  ConsumerState<WebhooksPane> createState() => _WebhooksPaneState();
}

class _WebhooksPaneState extends ConsumerState<WebhooksPane>
    with GuardedActionState<WebhooksPane> {
  final _label = TextEditingController();
  Channel? _channel;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _label.addListener(_labelChanged);
  }

  void _labelChanged() => setState(() {});

  bool get _ready => _channel != null && _label.text.trim().isNotEmpty;

  @override
  void dispose() {
    _label.removeListener(_labelChanged);
    _label.dispose();
    super.dispose();
  }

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
    // A pending reveal is the only copy of the last URL, so a second create waits for it.
    if (ref.read(webhookSecretRevealProvider) != null) return;
    final channel = _channel;
    final label = _label.text.trim();
    if (channel == null || label.isEmpty) return;
    setState(() => _busy = true);
    api.NewWebhook? created;
    final container = ProviderScope.containerOf(context, listen: false);
    final ok = await guard(
      whatFailed: 'create the webhook',
      action: () async {
        created = await container
            .read(apiProvider)
            .createWebhook(channel.id, label);
      },
    );
    final minted = created;
    if (ok && minted != null) revealWebhookSecret(container, minted);
    if (ok) container.invalidate(webhooksProvider);
    if (!mounted) return;
    setState(() {
      _busy = false;
      if (ok && minted != null) {
        _label.clear();
        _channel = null;
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final webhooks = ref.watch(webhooksProvider);
    final justCreated = ref.watch(webhookSecretRevealProvider);
    final revealPending = justCreated != null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (justCreated case final created?)
          SettingsSecretReveal(
            warning:
                'Copy ${created.created.webhook.label}\'s URL now, because it '
                'is shown only this once. If you lose it, rotate it for a new '
                'one.',
            value: created.url.toString(),
            valueSemanticsLabel:
                'Webhook URL for ${created.created.webhook.label}',
            copyLabel: 'Copy URL',
            onDismiss: () =>
                ref.read(webhookSecretRevealProvider.notifier).state = null,
          ),
        SettingsSectionCard(
          title: ActionLabels.createWebhook,
          children: [
            SettingsCardBlock(
              gap: AppSpacing.s12,
              children: [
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
                    onSubmitted: (_) =>
                        _busy || !_ready || revealPending ? null : _create(),
                  ),
                ),
                Align(
                  alignment: Alignment.centerLeft,
                  child: AppButton(
                    label: ActionLabels.createWebhook,
                    variant: AppButtonVariant.primary,
                    onPressed: _busy || !_ready || revealPending
                        ? null
                        : _create,
                  ),
                ),
                if (actionError case final error?)
                  AppErrorState(message: error, onDismiss: clearActionError),
              ],
            ),
          ],
        ),
        AppAsyncView<List<api.Webhook>>(
          value: AppAsyncState(
            data: webhooks.valueOrNull,
            error: webhooks.error,
          ),
          center: false,
          errorMessage: 'Could not load the webhooks.',
          onRetry: () => ref.invalidate(webhooksProvider),
          data: (context, list) => SettingsSectionCard(
            title: 'Webhooks in this Space',
            children: [
              if (list.isEmpty)
                const SettingsEmptyState(
                  icon: AppIcons.webhook,
                  title: 'No webhooks yet.',
                  detail: 'Create one above to post into a channel from a URL.',
                )
              else
                for (final webhook in list) _WebhookRow(webhook: webhook),
            ],
          ),
        ),
      ],
    );
  }
}

class _WebhookRow extends ConsumerStatefulWidget {
  const _WebhookRow({required this.webhook});

  final api.Webhook webhook;

  @override
  ConsumerState<_WebhookRow> createState() => _WebhookRowState();
}

class _WebhookRowState extends ConsumerState<_WebhookRow>
    with GuardedActionState<_WebhookRow> {
  bool _busy = false;

  Future<void> _revoke() async {
    final confirmed = await confirmDangerousAction(
      context,
      title: 'Revoke ${widget.webhook.label}?',
      message:
          'Its URL will stop accepting posts immediately. Anything already '
          'sent through it stays in the channel.',
      confirmLabel: 'Revoke',
    );
    if (!confirmed || !mounted) return;
    setState(() => _busy = true);
    final container = ProviderScope.containerOf(context, listen: false);
    final ok = await guard(
      whatFailed: 'revoke ${api.notForLog(widget.webhook.label)}',
      action: () =>
          container.read(apiProvider).revokeWebhook(widget.webhook.id),
    );
    if (ok) container.invalidate(webhooksProvider);
    if (mounted) setState(() => _busy = false);
  }

  Future<void> _rotate() async {
    // A pending reveal is the only copy of the last URL, so a second rotate waits for it.
    if (ref.read(webhookSecretRevealProvider) != null) return;
    final confirmed = await confirmDangerousAction(
      context,
      title: 'Rotate ${widget.webhook.label}?',
      message:
          'Its current URL stops working immediately, and you will get a new '
          'one to paste into whatever was using it. What it already posted '
          'stays attributed to it.',
      confirmLabel: 'Rotate',
    );
    if (!confirmed || !mounted) return;
    setState(() => _busy = true);
    api.NewWebhook? rotated;
    final container = ProviderScope.containerOf(context, listen: false);
    final ok = await guard(
      whatFailed: 'rotate ${api.notForLog(widget.webhook.label)}',
      action: () async {
        rotated = await container
            .read(apiProvider)
            .rotateWebhook(widget.webhook.id);
      },
    );
    final minted = rotated;
    if (ok && minted != null) revealWebhookSecret(container, minted);
    if (ok) container.invalidate(webhooksProvider);
    if (mounted) setState(() => _busy = false);
  }

  Future<void> _changePicture(BuildContext button) async {
    final webhook = widget.webhook;
    final container = ProviderScope.containerOf(context, listen: false);
    final action = await showAvatarPhotoMenu(
      button,
      canTake: container.read(avatarCameraCaptureProvider) != null,
      canRemove: webhook.avatarUpdatedAt != null,
    );
    if (action == null || !mounted) return;
    clearActionError();
    final bytes = await pickAvatar(
      context,
      action,
      onError: setActionError,
      title: 'Crop the picture',
      circular: false,
    );
    final isRemoval = action == AvatarPhotoAction.remove;
    if (!mounted || (bytes == null && !isRemoval)) return;
    setState(() => _busy = true);
    final client = container.read(apiProvider);
    final ok = await guard(
      whatFailed: 'change the picture of ${api.notForLog(webhook.label)}',
      action: () => bytes == null
          ? client.deleteWebhookAvatar(webhook.id)
          : client.uploadWebhookAvatar(webhook.id, bytes),
    );
    if (ok) container.invalidate(webhooksProvider);
    if (mounted) setState(() => _busy = false);
  }

  @override
  Widget build(BuildContext context) {
    final webhook = widget.webhook;
    final revealPending = ref.watch(webhookSecretRevealProvider) != null;
    return SettingsDetailRow(
      icon: AppIcons.webhook,
      leading: webhook.avatarUpdatedAt == null
          ? null
          : UserAvatar.known(
              userId: webhook.userId,
              name: webhook.label,
              avatarUpdatedAt: webhook.avatarUpdatedAt,
              subject: AvatarSubject.webhook,
              size: AppAvatarSize.s32,
            ),
      title: webhook.label,
      detail: [
        if (webhook.createdByDisplayName case final minter?)
          'Minted by $minter.',
        if (webhook.lastDeliveryAt case final at?)
          webhookDeliveryLabel(at, DateTime.now())
        else
          'Never delivered yet.',
      ].join(' '),
      stackTrailingWhenNarrow: true,
      stackBelowWidth: 400,
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          // Null from a server too old to give a webhook a picture.
          if (webhook.userId != null)
            Builder(
              builder: (button) => AppIconButton(
                icon: AppIcons.image,
                semanticLabel: 'Change the picture of ${webhook.label}',
                onPressed: _busy ? null : () => _changePicture(button),
              ),
            ),
          AppIconButton(
            icon: AppIcons.edit,
            semanticLabel: 'Rename ${webhook.label}',
            onPressed: () => showRenameWebhookSheet(context, webhook),
          ),
          AppIconButton(
            icon: AppIcons.retry,
            semanticLabel: 'Rotate ${webhook.label}',
            onPressed: _busy || revealPending ? null : _rotate,
          ),
          AppIconButton(
            icon: AppIcons.revoke,
            semanticLabel: 'Revoke ${webhook.label}',
            variant: AppIconButtonVariant.danger,
            onPressed: _busy ? null : _revoke,
          ),
        ],
      ),
      error: actionError,
      onErrorDismiss: clearActionError,
    );
  }
}

/// "Last delivered 3h ago", so a silent integration reads as silent.
String webhookDeliveryLabel(int deliveredAtMs, DateTime now) {
  return 'Last delivered ${formatRelativeAgeMs(deliveredAtMs, now: now)}';
}

/// Opens the label editor for one webhook.
Future<void> showRenameWebhookSheet(
  BuildContext context,
  api.Webhook webhook,
) => showNameSheet(
  context,
  title: 'Rename ${webhook.label}',
  fieldLabel: 'Webhook label',
  initial: webhook.label,
  maxChars: api.InputLimits.name,
  whatFailed: 'rename ${api.notForLog(webhook.label)}',
  onSave: (container, label) async {
    await container.read(apiProvider).renameWebhook(webhook.id, label);
    container.invalidate(webhooksProvider);
  },
);
