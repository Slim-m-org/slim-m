// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The one-time card for a bot's token: a compose file for one of slim-m's own
/// bots, the bare values for any other program.
library;

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../providers/providers.dart';
import '../../providers/bot_compose_file.dart';
import '../../providers/ready_bots.dart';
import '../../providers/secret_reveal.dart';
import '../../providers/theme_file_io.dart';
import '../../widgets/bot_env_block.dart';
import '../../widgets/ready_bot_fields.dart';
import '../../widgets/settings_secret_reveal.dart';
import '../../widgets/settings_select_row.dart';

class BotTokenCard extends ConsumerWidget {
  const BotTokenCard(this.reveal, {super.key, this.waiting});

  final BotReveal reveal;

  /// See [SettingsSecretReveal.waiting].
  final String? waiting;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final created = reveal.created;
    final ready = reveal.ready;
    final server = ref.watch(serverUrlProvider);
    final address = botHostAddress(server);
    final name = created.bot.username;
    return SettingsSecretReveal(
      title: ready == null ? '$name\'s token' : '$name\'s compose file',
      fields: [
        SecretField(
          label: 'Token',
          value: created.token,
          copyLabel: 'Copy token',
        ),
        if (ready == null) ...[
          botEnvField(url: server, token: created.token),
          if (created.discordToken case final token?) ...[
            SecretField(
              label: 'Discord token',
              value: token,
              copyLabel: 'Copy Discord token',
            ),
            SecretField(
              label: 'Discord API',
              // Written the way it stands in for `https://discord.com`, without a slash.
              value: botAddress(server),
              copyLabel: 'Copy address',
            ),
          ],
        ],
      ],
      rows: reveal.isReissue && address != null ? _whichBot(ref) : const [],
      file: ready == null || address == null
          ? null
          : _file(ref, ready, address: address),
      waiting: waiting,
      onDismiss: () => ref.read(botSecretRevealProvider.notifier).state = null,
    );
  }

  /// A name proves nothing about the program behind it, so the admin says which one it is.
  List<Widget> _whichBot(WidgetRef ref) {
    final bots = ref.watch(readyBotsProvider).valueOrNull ?? const [];
    final shown = ref.read(botSecretRevealProvider.notifier);
    return [
      if (bots.isNotEmpty)
        ReadyBotRow(
          label: 'Compose file',
          unknownLabel: 'Which bot is it?',
          bots: bots,
          value: reveal.ready,
          onChanged: (bot) => shown.update((now) => now?.asBot(bot)),
        ),
      if (reveal.ready case final ready? when ready.settings.isNotEmpty)
        ReadyBotFields(
          bot: ready,
          values: reveal.settings,
          onChanged: (name, value) => shown.update(
            (now) => now?.asBot(now.ready, {...now.settings, name: value}),
          ),
        ),
    ];
  }

  SecretFile _file(WidgetRef ref, ReadyBot ready, {required String address}) {
    final text = botComposeFile(
      bot: ready,
      address: address,
      token: reveal.created.token,
      settings: reveal.settings,
    );
    return SecretFile(
      text: text,
      copyLabel: 'Copy compose file',
      isComplete: !ready.lacks(reveal.settings),
      onSave: () => ref.read(themeFileSaverProvider)(
        botComposeFileName,
        utf8.encode(text),
      ),
      steps: [
        'Save as `$botComposeFileName` in a new folder.',
        'Run `docker compose up -d` there.',
        ready.nextStep(reveal.created.bot.prefix),
      ],
    );
  }
}

/// Picks one of [bots], each with what it does under its name.
class ReadyBotRow extends StatelessWidget {
  const ReadyBotRow({
    super.key,
    required this.label,
    required this.bots,
    required this.value,
    required this.onChanged,
    this.unknownLabel = 'Choose',
    this.description,
  });

  final String label;
  final String unknownLabel;
  final String? description;
  final List<ReadyBot> bots;
  final ReadyBot? value;
  final ValueChanged<ReadyBot> onChanged;

  @override
  Widget build(BuildContext context) => SettingsSelectRow<ReadyBot>(
    label: label,
    sheetTitle: 'Ready-made bots',
    unknownLabel: unknownLabel,
    description: description,
    value: value,
    // Nothing to open until the list is read.
    enabled: bots.isNotEmpty,
    choices: [
      for (final bot in bots)
        SettingsChoice(value: bot, label: bot.name, detail: bot.summary),
    ],
    onChanged: onChanged,
  );
}
