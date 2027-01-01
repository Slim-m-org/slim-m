// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// How each channel keeps up with Discord, folded: most owners never open it.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;

import '../../../api_failure.dart';
import '../../../format.dart';
import '../../../widgets/run_guarded.dart';
import '../../channels/providers/linkable_channels.dart';
import '../../settings/widgets/settings_disclosure.dart';
import '../../settings/widgets/settings_select_row.dart';
import '../providers/discord_sync.dart';

const _choices = [
  SettingsChoice(
    value: api.DiscordLinkMode.replies,
    label: 'Replies',
    isDefault: true,
  ),
  SettingsChoice(
    value: api.DiscordLinkMode.fromDiscord,
    label: 'Only from Discord',
  ),
  SettingsChoice(value: api.DiscordLinkMode.off, label: 'Off'),
];

class DiscordSyncChannels extends ConsumerWidget {
  const DiscordSyncChannels(this.channels, {super.key});

  final List<api.DiscordLinkChannel> channels;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final names = {
      for (final channel in ref.watch(linkableChannelsProvider))
        channel.id: channel.name,
    };
    final shown = [
      for (final channel in channels)
        if (names[channel.channelId] case final name?)
          (channel: channel, name: name),
    ];
    if (shown.isEmpty) return const SizedBox.shrink();
    final withReplies = shown
        .where((c) => c.channel.mode == api.DiscordLinkMode.replies)
        .length;
    return SettingsDisclosure(
      title: 'Channels',
      summary: withReplies == shown.length
          ? 'Replies in all'
          : 'Replies in ${formatCount(withReplies)} of '
                '${formatCount(shown.length)}',
      children: [
        for (final (:channel, :name) in shown)
          _ChannelRow(channel, name, key: ValueKey(channel.channelId)),
      ],
    );
  }
}

class _ChannelRow extends ConsumerStatefulWidget {
  const _ChannelRow(this.channel, this.name, {super.key});

  final api.DiscordLinkChannel channel;
  final String name;

  @override
  ConsumerState<_ChannelRow> createState() => _ChannelRowState();
}

class _ChannelRowState extends ConsumerState<_ChannelRow>
    with GuardedActionState<_ChannelRow> {
  /// What was just picked, until the server's own answer shows it.
  api.DiscordLinkMode? _picked;

  Future<void> _pick(api.DiscordLinkMode mode) async {
    final actions = ref.read(discordSyncActionsProvider);
    setState(() => _picked = mode);
    final isSaved = await guard(
      whatFailed: 'change this channel',
      action: () => actions.setMode(widget.channel.channelId, mode),
    );
    if (!isSaved && mounted) setState(() => _picked = null);
  }

  @override
  void didUpdateWidget(_ChannelRow old) {
    super.didUpdateWidget(old);
    if (widget.channel.mode == _picked) _picked = null;
  }

  @override
  Widget build(BuildContext context) => SettingsSelectRow<api.DiscordLinkMode?>(
    label: '#${widget.name}',
    value: _picked ?? widget.channel.mode,
    choices: _choices,
    unknownLabel: 'Other',
    errorText:
        actionError ??
        switch (widget.channel.problem) {
          final problem? => sentenceCase(problem),
          null => null,
        },
    onChanged: (mode) {
      if (mode != null) unawaited(_pick(mode));
    },
  );
}
