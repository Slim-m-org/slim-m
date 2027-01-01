// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Choosing the channels and what comes with them, once the owner agreed.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart';

import '../../../format.dart';
import '../../../widgets/run_guarded.dart';
import '../../../providers/admin_providers.dart' show spaceRetentionProvider;
import '../../settings/widgets/settings_detail_row.dart';
import '../../settings/widgets/settings_disclosure.dart';
import '../../settings/widgets/settings_info_line.dart';
import '../../settings/widgets/settings_section_header.dart';
import '../../settings/widgets/settings_select_row.dart';
import '../../settings/widgets/settings_toggle_row.dart';
import '../providers/move_server.dart';
import '../providers/move_server_words.dart';
import 'file_quality_row.dart';

class MoveServerChoose extends ConsumerStatefulWidget {
  const MoveServerChoose(this.import, {super.key});

  final api.DiscordImport import;

  @override
  ConsumerState<MoveServerChoose> createState() => _MoveServerChooseState();
}

class _MoveServerChooseState extends ConsumerState<MoveServerChoose>
    with GuardedActionState<MoveServerChoose> {
  late final api.DiscordImportOptions _asked = widget.import.options;
  late bool _identity = _asked.identity;
  late bool _files = _asked.files;

  /// Null while the server cannot compress pictures.
  late bool? _optimize = _asked.optimizeFiles;
  late bool _avatars = _asked.avatars;
  late bool _privateThreads = _asked.privateThreads;
  late bool _everyoneRights = _asked.everyoneRights;
  late api.DiscordImportCheck _check = _asked.check;

  /// The channels left out; what Discord adds meanwhile is copied.
  final _without = <String>{};

  /// An export says what its workspace is called in the name of the file only.
  bool get _hasName =>
      !_isSlack ||
      (widget.import.export?.preview?.workspace.isNotEmpty ?? false);

  bool get _isSlack => widget.import.origin == api.ImportOrigin.slack;

  bool _preselected = false;
  bool _busy = false;
  bool _cancelling = false;

  /// Whether an earlier copy of this server is here.
  bool get _again {
    final here = ref.watch(
      discordImportProvider.select((o) => o.valueOrNull?.copied?.guildId),
    );
    return here != null && here == widget.import.guildId;
  }

  /// What the server proposes: on a later copy the channels copied before.
  void _preselect(List<api.DiscordImportChannel> list) {
    if (_preselected) return;
    _preselected = true;
    final proposed = _asked.channels;
    if (proposed == null) return;
    _without.addAll([
      for (final channel in list)
        if (!proposed.contains(channel.id)) channel.id,
    ]);
  }

  Map<api.DiscordImportCheck, String> _checks(bool again) =>
      again ? _laterChecks : _firstChecks;

  /// What was asked for, unless this copy does not offer it.
  api.DiscordImportCheck _chosenCheck(bool again) =>
      _checks(again).containsKey(_check) ? _check : _checks(again).keys.first;

  Future<void> _start(
    List<api.DiscordImportChannel> channels, {
    required bool again,
  }) async {
    // A busy button hands its focus back to the switch used before it.
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() => _busy = true);
    await guard(
      whatFailed: 'start the copy',
      action: () => ref
          .read(moveServerActionsProvider)
          .start(
            api.DiscordImportOptions(
              channels: _without.isEmpty
                  ? null
                  : [
                      for (final channel in channels)
                        if (!_without.contains(channel.id)) channel.id,
                    ],
              identity: _identity && _hasName,
              files: _files,
              optimizeFiles: _optimize,
              avatars: _avatars,
              privateThreads: _privateThreads,
              everyoneRights: _everyoneRights,
              check: _chosenCheck(again),
            ),
          ),
    );
    if (mounted) setState(() => _busy = false);
  }

  Future<void> _cancel() async {
    setState(() => _cancelling = true);
    await guard(
      whatFailed: 'cancel the copy',
      action: ref.read(moveServerActionsProvider).cancel,
    );
    if (mounted) setState(() => _cancelling = false);
  }

  @override
  Widget build(BuildContext context) {
    final provider = discordImportChannelsProvider(widget.import.id);
    final channels = ref.watch(provider);
    final list = channels.valueOrNull;
    if (list != null) _preselect(list);
    final again = _again;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SettingsSectionCard(
          topGap: AppSpacing.s16,
          children: [
            if (list != null) ..._channelRows(list),
            if (wantsAnotherToken(widget.import))
              const SettingsInfoLine(
                'The channels come once the bot has its new token.',
              )
            else if (channels.hasError && !channels.isLoading)
              SettingsCardBlock(
                children: [
                  AppErrorState(
                    message: 'Could not load the channels.',
                    onRetry: () => ref.invalidate(provider),
                  ),
                ],
              )
            else if (list == null)
              _Counting(isSlack: _isSlack),
          ],
        ),
        _optionsCard(list, again: again),
        _startCard(list, again: again),
      ],
    );
  }

  Iterable<api.DiscordImportChannel> _chosen(
    List<api.DiscordImportChannel> list,
  ) => list.where((channel) => !_without.contains(channel.id));

  List<Widget> _channelRows(List<api.DiscordImportChannel> list) {
    final chosen = _chosen(list);
    final hidden = chosen.where((channel) => channel.historyHidden).length;
    final newOnes = list
        .where((c) => c.isNew && _without.contains(c.id))
        .length;
    return [
      SettingsDisclosure(
        toggleKey: const Key('move-server-channels'),
        title: 'Channels',
        summary: _without.isEmpty
            ? 'All ${formatCount(list.length)}'
            : '${formatCount(chosen.length)} of ${formatCount(list.length)}',
        children: _channelList(list),
      ),
      if (newOnes > 0)
        SettingsInfoLine(
          '${countOf(newOnes, 'channel is', 'channels are')} new on '
          '${widget.import.origin.label} and not chosen.',
        ),
      if (hidden > 0)
        SettingsInfoLine(
          'Some people cannot read the history of '
          '${countOf(hidden, 'channel', 'channels')} on Discord. They will not '
          'see ${hidden == 1 ? 'it' : 'them'} here.',
          warn: true,
        ),
    ];
  }

  List<Widget> _channelList(List<api.DiscordImportChannel> list) {
    final byCategory = <String, List<api.DiscordImportChannel>>{};
    for (final channel in list) {
      (byCategory[channel.category ?? ''] ??= []).add(channel);
    }
    final counted = list.any(
      (channel) => channel.messages != null || channel.isCounting,
    );
    return [
      SettingsActionRow(
        message: 'Turn off what should stay behind.',
        action: AppButton(
          label: _without.isEmpty ? 'None' : 'All',
          size: AppButtonSize.sm,
          semanticLabel: _without.isEmpty
              ? 'Choose no channel'
              : 'Choose all channels',
          onPressed: () => setState(() {
            _without.isEmpty
                ? _without.addAll([for (final channel in list) channel.id])
                : _without.clear();
          }),
        ),
      ),
      for (final MapEntry(key: name, value: channels)
          in byCategory.entries) ...[
        if (name.isNotEmpty) SettingsGroupLabelRow(name),
        for (final channel in channels) _channelRow(channel, counted: counted),
      ],
    ];
  }

  Widget _channelRow(
    api.DiscordImportChannel channel, {
    required bool counted,
  }) => SettingsToggleRow(
    key: ValueKey(channel.id),
    label: channel.name,
    semanticLabel: 'Copy ${channel.name}',
    description: _channelDetail(channel, counted: counted),
    leading: Icon(
      channel.kind == 'voice' ? AppIcons.voice : AppIcons.hash,
      size: AppSizes.icon16,
      color: Theme.of(context).extension<AppTokens>()!.textSecondary,
    ),
    value: !_without.contains(channel.id),
    onChanged: (on) => setState(
      () => on ? _without.remove(channel.id) : _without.add(channel.id),
    ),
  );

  /// The number is left out when Discord counted no channel at all, rather than
  /// saying so on every row.
  String? _channelDetail(
    api.DiscordImportChannel channel, {
    required bool counted,
  }) {
    final said = [
      if (channel.isNew) 'new on ${widget.import.origin.label}',
      if (counted)
        switch (channel.messages) {
          final messages? => countOf(messages, 'message', 'messages'),
          null => channel.isCounting ? 'counting messages' : 'not counted',
        },
      if (channel.historyHidden) 'not for everyone',
    ].join(', ');
    return said.isEmpty ? null : '${said[0].toUpperCase()}${said.substring(1)}';
  }

  Widget _optionsCard(
    List<api.DiscordImportChannel>? list, {
    required bool again,
  }) => SettingsSectionCard(
    title: 'Also copied',
    children: [
      if (!_isSlack)
        SettingsToggleRow(
          label: 'Server name and picture',
          semanticLabel: 'Copy the server name and picture',
          description: 'This Space takes them over.',
          value: _identity,
          onChanged: (on) => setState(() => _identity = on),
        )
      else if (_hasName)
        SettingsToggleRow(
          label: 'Workspace name',
          semanticLabel: 'Copy the workspace name',
          description: 'This Space uses this name.',
          value: _identity,
          onChanged: (on) => setState(() => _identity = on),
        ),
      SettingsToggleRow(
        label: 'Files',
        semanticLabel: 'Copy files',
        description: _isSlack
            ? 'Fetched from Slack, which can take hours.'
            : 'Pictures, videos and other attachments.',
        value: _files,
        onChanged: (on) => setState(() => _files = on),
      ),
      if (_optimize case final optimize? when _files)
        FileQualityRow(
          optimize: optimize,
          onChanged: (optimize) => setState(() => _optimize = optimize),
        ),
      SettingsToggleRow(
        label: 'Pictures of people',
        semanticLabel: 'Copy pictures of people',
        value: _avatars,
        onChanged: (on) => setState(() => _avatars = on),
      ),
      if (!_isSlack) ..._discordOptions(list, again: again),
    ],
  );

  /// What only a Discord server has.
  List<Widget> _discordOptions(
    List<api.DiscordImportChannel>? list, {
    required bool again,
  }) => [
    SettingsToggleRow(
      label: 'Private threads',
      semanticLabel: 'Copy private threads',
      description: 'Seen by their members and by whoever manages channels.',
      value: _privateThreads,
      onChanged: (on) => setState(() => _privateThreads = on),
    ),
    if (list != null && _privateThreads)
      if (threadsLeftBehind(_chosen(list), widget.import.privateThreadsFit)
          case (:final words, :final isKnown))
        SettingsInfoLine(words, warn: isKnown),
    SettingsToggleRow(
      label: 'Rights of everyone',
      semanticLabel: 'Copy the rights of everyone',
      description: 'Changes what everyone may do in a Space already in use.',
      value: _everyoneRights,
      onChanged: (on) => setState(() => _everyoneRights = on),
    ),
    SettingsDisclosure(
      title: 'Advanced',
      summary: _checks(again)[_chosenCheck(again)]!,
      children: [
        SettingsSelectRow<api.DiscordImportCheck>(
          label: again ? 'Compare with Discord' : 'Check at the end',
          description: again
              ? 'Recent messages only is faster but misses older edits.'
              : 'Reading everything again takes twice as long.',
          value: _chosenCheck(again),
          choices: [
            for (final MapEntry(:key, :value) in _checks(again).entries)
              SettingsChoice(value: key, label: value),
          ],
          onChanged: (check) => setState(() => _check = check),
        ),
      ],
    ),
  ];

  Widget _startCard(
    List<api.DiscordImportChannel>? list, {
    required bool again,
  }) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final nothing = list == null || _chosen(list).isEmpty;
    final days = ref.watch(spaceRetentionProvider).valueOrNull ?? 0;
    return SettingsSectionCard(
      children: [
        if (days > 0)
          SettingsInfoLine(
            'This Space deletes messages after $days days, and copied ones '
            'as well. Change it under $retentionPlace first.',
            warn: true,
          ),
        SettingsCardBlock(
          gap: AppSpacing.s12,
          children: [
            Text(
              list == null
                  ? 'Waiting for the channels.'
                  : _forecast(_chosen(list), again: again),
              style: AppText.ui.copyWith(color: tokens.textPrimary),
            ),
            if (again)
              Text(
                'Names, topics, the order of channels, permissions, roles and '
                'removed pins stay as they are here, because you may have '
                'changed them.',
                style: AppText.caption.copyWith(color: tokens.textSecondary),
              ),
            Text(
              'You can pause or stop at any time, and remove the copy '
              'afterwards.',
              style: AppText.caption.copyWith(color: tokens.textSecondary),
            ),
            Wrap(
              spacing: AppSpacing.s8,
              runSpacing: AppSpacing.s8,
              children: [
                AppButton(
                  label: 'Start copying',
                  variant: AppButtonVariant.primary,
                  busy: _busy,
                  disabled: nothing || _cancelling,
                  onPressed: () => unawaited(_start(list!, again: again)),
                ),
                AppButton(
                  label: 'Cancel',
                  variant: AppButtonVariant.ghost,
                  busy: _cancelling,
                  disabled: _busy,
                  onPressed: () => unawaited(_cancel()),
                ),
              ],
            ),
            if (actionError case final error?)
              AppErrorState(message: error, onDismiss: clearActionError),
          ],
        ),
      ],
    );
  }

  String _forecast(
    Iterable<api.DiscordImportChannel> chosen, {
    required bool again,
  }) {
    if (chosen.isEmpty) return 'Choose at least one channel.';
    if (_isSlack) {
      final messages = chosen.fold(0, (sum, c) => sum + (c.messages ?? 0));
      final time = roughTime(secondsForExport(messages));
      return 'The messages take $time.${_files ? ' The files come after them.' : ''}';
    }
    if (again && _chosenCheck(again) == api.DiscordImportCheck.quick) {
      return 'Takes less time than the first copy.';
    }
    if (chosen.any((c) => c.isCounting && c.messages == null)) {
      return 'Discord is still counting the messages. You can start already.';
    }
    final seconds = estimatedSeconds(chosen);
    if (seconds == null) return 'Discord did not say how much there is.';
    final uncounted = chosen.any((channel) => channel.messages == null);
    return 'Takes ${roughTime(seconds)}${uncounted ? ' or longer' : ''}.';
  }
}

const _firstChecks = {
  api.DiscordImportCheck.counts: 'Compare the numbers',
  api.DiscordImportCheck.full: 'Read everything again',
  api.DiscordImportCheck.off: 'No check',
};

const _laterChecks = {
  api.DiscordImportCheck.counts: 'All messages',
  api.DiscordImportCheck.quick: 'Recent messages only',
  api.DiscordImportCheck.off: 'Nothing',
};

class _Counting extends StatelessWidget {
  const _Counting({required this.isSlack});

  final bool isSlack;

  @override
  Widget build(BuildContext context) => SettingsCardBlock(
    gap: AppSpacing.s8,
    children: [
      const LinearProgressIndicator(),
      Text(
        isSlack
            ? 'Loading the channels.'
            : 'Discord is counting the messages. This can take ten seconds.',
        style: AppText.caption.copyWith(
          color: Theme.of(context).extension<AppTokens>()!.textSecondary,
        ),
      ),
    ],
  );
}
