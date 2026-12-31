// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The webhooks of a Space, one menu each. See
/// `docs/decisions/0030-incoming-webhooks.md`.
///
/// A new delivery URL is shown once, here, and unrecoverable afterwards,
/// mirroring `bots_screen.dart`'s token reveal.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart';

import '../../../../providers/admin_providers.dart';
import '../../providers/secret_reveal.dart';
import '../../widgets/settings_empty.dart';
import '../../widgets/settings_secret_reveal.dart';
import '../../widgets/settings_section_header.dart';
import 'webhook_row.dart';

class WebhooksPane extends ConsumerWidget {
  const WebhooksPane({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final webhooks = ref.watch(webhooksProvider);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (ref.watch(webhookSecretRevealProvider) case final revealed?)
          SettingsSecretReveal(
            title: revealed.created.webhook.label,
            fields: [
              SecretField(
                label: 'URL',
                value: revealed.url.toString(),
                copyLabel: 'Copy URL',
              ),
            ],
            waiting: 'Press Done before you create another webhook.',
            onDismiss: () =>
                ref.read(webhookSecretRevealProvider.notifier).state = null,
          ),
        AppAsyncView<List<api.Webhook>>(
          value: AppAsyncState(
            data: webhooks.valueOrNull,
            error: webhooks.error,
          ),
          fromTop: kSettingsFirstCardGap,
          errorMessage: 'Could not load the webhooks.',
          onRetry: () => ref.invalidate(webhooksProvider),
          data: (context, list) => SettingsSectionCard(
            topGap: kSettingsFirstCardGap,
            children: [
              if (list.isEmpty)
                const SettingsEmptyState(
                  icon: AppIcons.webhook,
                  title: 'No webhooks yet.',
                  detail: 'A webhook lets another service post into a channel.',
                )
              else
                for (final webhook in list)
                  WebhookRow(key: ValueKey(webhook.id), webhook: webhook),
            ],
          ),
        ),
      ],
    );
  }
}
