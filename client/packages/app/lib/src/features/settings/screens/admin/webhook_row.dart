// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// One webhook in the Webhooks pane: who made it, when it last delivered, and
/// a menu with everything that can be done to it.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart';

import '../../../../format.dart';
import '../../../../providers/admin_providers.dart';
import '../../../../providers/providers.dart';
import '../../../../widgets/confirm_dialog.dart';
import '../../../../widgets/name_sheet.dart';
import '../../../../widgets/run_guarded.dart';
import '../../../members/providers/avatar_subject.dart';
import '../../../members/widgets/avatar_photo_menu.dart';
import '../../../members/widgets/avatar_pick.dart';
import '../../../members/widgets/user_avatar.dart';
import '../../providers/secret_reveal.dart';
import '../../widgets/settings_detail_row.dart';
import '../../widgets/settings_menu_row.dart';

class WebhookRow extends ConsumerStatefulWidget {
  const WebhookRow({super.key, required this.webhook});

  final api.Webhook webhook;

  @override
  ConsumerState<WebhookRow> createState() => _WebhookRowState();
}

class _WebhookRowState extends ConsumerState<WebhookRow>
    with GuardedActionState<WebhookRow> {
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
      title: 'Give ${widget.webhook.label} a new URL?',
      message:
          'Its current URL stops working now, and you get a new one to paste '
          'into whatever was using it. What it already posted stays '
          'attributed to it.',
      confirmLabel: 'New URL',
    );
    if (!confirmed || !mounted) return;
    setState(() => _busy = true);
    api.NewWebhook? rotated;
    final container = ProviderScope.containerOf(context, listen: false);
    final ok = await guard(
      whatFailed: 'give ${api.notForLog(widget.webhook.label)} a new URL',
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

  Future<void> _changePicture(BuildContext anchor) async {
    final webhook = widget.webhook;
    final container = ProviderScope.containerOf(context, listen: false);
    final action = await showAvatarPhotoMenu(
      anchor,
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

  List<Widget> _menuItems(VoidCallback close, BuildContext anchor) {
    final webhook = widget.webhook;
    final isRevealPending = ref.read(webhookSecretRevealProvider) != null;
    VoidCallback? unlessBusy(Future<void> Function() action) => _busy
        ? null
        : () {
            close();
            unawaited(action());
          };
    return [
      // Null from a server too old to give a webhook a picture.
      if (webhook.userId != null)
        AppMenuItem(
          label: 'Picture',
          leading: AppIcons.image,
          onTap: unlessBusy(() => _changePicture(anchor)),
        ),
      AppMenuItem(
        label: 'Rename',
        leading: AppIcons.edit,
        onTap: () {
          close();
          unawaited(showRenameWebhookSheet(context, webhook));
        },
      ),
      AppMenuItem(
        label: 'New URL',
        leading: AppIcons.retry,
        onTap: isRevealPending ? null : unlessBusy(_rotate),
      ),
      const AppMenuDivider(),
      AppMenuItem(
        label: 'Revoke',
        leading: AppIcons.revoke,
        tone: AppMenuItemTone.danger,
        onTap: unlessBusy(_revoke),
      ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final webhook = widget.webhook;
    return SettingsMenuRow(
      semanticLabel: 'Manage ${webhook.label}',
      itemsBuilder: _menuItems,
      builder: (_, kebab) => SettingsDetailRow(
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
          if (webhook.createdByDisplayName case final maker?) 'Made by $maker.',
          if (webhook.lastDeliveryAt case final at?)
            '${webhookDeliveryLabel(at, DateTime.now())}.'
          else
            'Never delivered yet.',
        ].join(' '),
        trailing: kebab,
        trailingPadsItself: true,
        error: actionError,
        onErrorDismiss: clearActionError,
      ),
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
