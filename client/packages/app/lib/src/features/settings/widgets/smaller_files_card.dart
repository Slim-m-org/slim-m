// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Compressing the stored media, below the storage numbers: a check that
/// changes nothing, what it found, and the pass an administrator starts.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart';

import '../../../format.dart';
import '../../../permissions.dart';
import '../../../providers/admin_providers.dart';
import '../../../widgets/confirm_dialog.dart';
import '../../../widgets/load_error_block.dart';
import '../../../widgets/run_guarded.dart';
import '../providers/smaller_files.dart';
import 'settings_detail_row.dart';
import 'settings_info_line.dart';
import 'settings_section_header.dart';
import 'settings_segmented_row.dart';
import 'settings_select_row.dart';

const _title = 'Compress stored media';

class SmallerFilesCard extends ConsumerStatefulWidget {
  const SmallerFilesCard({super.key});

  @override
  ConsumerState<SmallerFilesCard> createState() => _SmallerFilesCardState();
}

class _SmallerFilesCardState extends ConsumerState<SmallerFilesCard>
    with GuardedActionState<SmallerFilesCard> {
  /// What was chosen here since the last check.
  api.SmallerFilesScope? _chosen;
  SmallerFilesKinds _kinds = SmallerFilesKinds.both;
  bool _busy = false;

  Future<void> _run(String whatFailed, Future<void> Function() action) async {
    setState(() => _busy = true);
    await guard(whatFailed: whatFailed, action: action);
    if (mounted) setState(() => _busy = false);
  }

  SmallerFilesActions get _actions => ref.read(smallerFilesActionsProvider);

  Future<void> _confirmStart(
    api.SmallerFiles said,
    SmallerFilesKinds kinds,
  ) async {
    final actions = _actions;
    final which = said.scope == api.SmallerFilesScope.copied
        ? 'imported'
        : 'all';
    final found = said.found!;
    final seconds =
        (kinds.hasPictures ? found.ofPictures.takesSeconds : 0) +
        (kinds.hasVideos ? found.ofVideos?.takesSeconds ?? 0 : 0);
    final sure = await confirmDangerousAction(
      context,
      title: 'Compress $which ${kinds.words}?',
      message:
          'Original files are permanently deleted. This cannot be undone.\n\n'
          'Runs in the background and takes ${roughTime(seconds)}.',
      confirmLabel: 'Compress',
    );
    if (sure && mounted) {
      await _run('start compression', () => actions.start(said.turn, kinds));
    }
  }

  @override
  Widget build(BuildContext context) {
    // The numbers above are from before the files got smaller.
    ref.listen(smallerFilesProvider, (was, now) {
      const running = api.SmallerFilesState.running;
      if (was?.valueOrNull?.state != running || now.isLoading) return;
      if (now.valueOrNull?.state != running) {
        ref.invalidate(spaceStorageProvider);
      }
    });
    final asked = ref.watch(smallerFilesProvider);
    final said = asked.valueOrNull;
    if (said == null) {
      if (!asked.hasError || asked.isLoading) return const SizedBox.shrink();
      return SettingsSectionCard(
        children: [
          LoadErrorBlock(
            message: 'Could not load media compression.',
            onRetry: () => ref.invalidate(smallerFilesProvider),
          ),
        ],
      );
    }
    final isAdmin = ref
        .watch(myPermissionsProvider)
        .hasPermission(Perm.administrator);
    return SettingsSectionCard(
      children: [
        ...switch (said.state) {
          null || api.SmallerFilesState.done => _toCheck(said),
          api.SmallerFilesState.checking => [_checking(said)],
          api.SmallerFilesState.checked => _checked(said, isAdmin: isAdmin),
          api.SmallerFilesState.running => _running(said),
          api.SmallerFilesState.paused when _isOfOthers(said) => _toCheck(said),
          api.SmallerFilesState.paused => _paused(said, isAdmin: isAdmin),
        },
        if (actionError case final error?)
          SettingsCardBlock(
            children: [
              AppErrorState(message: error, onDismiss: clearActionError),
            ],
          ),
      ],
    );
  }

  List<Widget> _toCheck(api.SmallerFiles said) => [
    SettingsDetailRow(
      title: _title,
      detail: switch (said.state) {
        api.SmallerFilesState.done => _saved(said),
        _ when said.hasVideoTranscoder =>
          'Re-encodes stored images and videos to save space. '
              'Analysis changes nothing.',
        _ =>
          'Re-encodes stored images to save space. Analysis changes nothing.',
      },
      trailing: _checkButton(said, 'Analyze'),
    ),
    if (said.hasCopiedFiles) _scopeRow(said),
  ];

  String _saved(api.SmallerFiles said) => said.made == 0
      ? 'Done. No file could be compressed further.'
      : 'Compressed ${SmallerFilesKinds.of(said).count(said.made)}, '
            '${formatByteSize(said.savedBytes)} saved.';

  AppButton _checkButton(
    api.SmallerFiles said,
    String label, {
    AppButtonVariant variant = AppButtonVariant.secondary,
  }) => AppButton(
    label: label,
    size: AppButtonSize.sm,
    variant: variant,
    semanticLabel: 'Analyze stored media',
    busy: _busy,
    onPressed: () => unawaited(
      _run(
        'analyze the stored files',
        () => _actions.check(_chosen ?? said.scope),
      ),
    ),
  );

  Widget _scopeRow(api.SmallerFiles said) =>
      SettingsSegmentedRow<api.SmallerFilesScope>(
        label: 'Source',
        description: 'Imported files were copied from another server.',
        value: _chosen ?? said.scope,
        choices: const [
          SettingsChoice(value: api.SmallerFilesScope.all, label: 'All files'),
          SettingsChoice(
            value: api.SmallerFilesScope.copied,
            label: 'Imported only',
          ),
        ],
        onChanged: (scope) => setState(() => _chosen = scope),
      );

  Widget _checking(api.SmallerFiles said) => SettingsDetailRow(
    title: _title,
    detail: said.total == 0
        ? 'Analyzing stored files.'
        : 'Analyzing ${formatCount(said.looked + 1)} of '
              '${_tried(said).count(said.total)}. '
              'No changes yet.',
    trailing: AppButton(
      label: 'Stop',
      size: AppButtonSize.sm,
      semanticLabel: 'Stop the analysis',
      busy: _busy,
      onPressed: () => unawaited(_run('stop the analysis', _actions.pause)),
    ),
  );

  SmallerFilesKinds _tried(api.SmallerFiles said) => said.hasVideoTranscoder
      ? SmallerFilesKinds.both
      : SmallerFilesKinds.pictures;

  List<Widget> _checked(api.SmallerFiles said, {required bool isAdmin}) {
    final found = said.found;
    if (found == null || _isOfOthers(said)) return _toCheck(said);
    final worthIt = found.worthIt;
    final canStart = worthIt != null && isAdmin;
    final canChoose = canStart && worthIt == SmallerFilesKinds.both;
    return [
      SettingsDetailRow(
        title: _title,
        detail: worthIt == null
            ? 'Analysis complete. No significant savings.'
            : isAdmin
            ? 'Analysis complete. Nothing has been changed.'
            : 'An administrator can start compression.',
        trailing: canStart
            ? AppButton(
                label: 'Compress',
                size: AppButtonSize.sm,
                variant: AppButtonVariant.primary,
                busy: _busy,
                onPressed: () => unawaited(
                  _confirmStart(said, canChoose ? _kinds : worthIt),
                ),
              )
            : _checkButton(said, 'Analyze again'),
      ),
      ..._foundRows(found, hasVideoTranscoder: said.hasVideoTranscoder),
      if (_basis(found) case final basis when basis.isNotEmpty)
        SettingsInfoLine('Estimate based on ${basis.join(' and ')}.'),
      if (canChoose) _kindsRow(),
      if (said.hasCopiedFiles) _scopeRow(said),
      if (canStart) _again(said),
    ];
  }

  Widget _kindsRow() => SettingsSegmentedRow<SmallerFilesKinds>(
    label: 'Media types',
    value: _kinds,
    choices: const [
      SettingsChoice(value: SmallerFilesKinds.both, label: 'All'),
      SettingsChoice(value: SmallerFilesKinds.pictures, label: 'Images'),
      SettingsChoice(value: SmallerFilesKinds.videos, label: 'Videos'),
    ],
    onChanged: (kinds) => setState(() => _kinds = kinds),
  );

  /// What the numbers rest on, where they are an estimate.
  List<String> _basis(api.SmallerFilesFound found) => [
    for (final (estimate, kinds) in [
      (found.ofPictures, SmallerFilesKinds.pictures),
      (found.ofVideos, SmallerFilesKinds.videos),
    ])
      if (estimate != null && estimate.savesFrom != estimate.savesTo)
        kinds.count(estimate.tried),
  ];

  List<Widget> _foundRows(
    api.SmallerFilesFound found, {
    required bool hasVideoTranscoder,
  }) {
    const stays = 'not compressed';
    String less(api.SmallerFilesEstimate said) => said.savesTo == 0
        ? 'no significant savings'
        : 'saves ${sizeRange(said.savesFrom, said.savesTo)} '
              '${_onOneLine('in ${roughTime(said.takesSeconds)}')}';
    return [
      for (final (name, amount, becomes) in [
        ('Images', found.pictures, less(found.ofPictures)),
        (
          'Videos',
          found.videos,
          switch (found.ofVideos) {
            final said? => less(said),
            null when hasVideoTranscoder => 'video transcoder not responding',
            null => 'requires the video transcoder',
          },
        ),
        ('Audio', found.sounds, stays),
        ('Other files', found.others, stays),
        ('Retained originals', found.originals, 'deleted'),
      ])
        if (amount.files > 0)
          _FoundRow('$name, ${formatByteSize(amount.bytes)}', becomes),
    ];
  }

  String _progress(api.SmallerFiles said) =>
      '${formatCount(said.looked)} of '
      '${SmallerFilesKinds.of(said).count(said.total)}, '
      '${_onOneLine('${formatByteSize(said.savedBytes)} saved')}';

  List<Widget> _running(api.SmallerFiles said) => [
    SettingsDetailRow(
      title: _title,
      detail: 'Compressing: ${_progress(said)}',
      trailing: AppButton(
        label: 'Pause',
        size: AppButtonSize.sm,
        semanticLabel: 'Pause compression',
        busy: _busy,
        onPressed: () => unawaited(_run('pause compression', _actions.pause)),
      ),
    ),
    if (said.waitingFor case final reason?)
      SettingsInfoLine(smallerFilesWait(reason)),
  ];

  /// Whether other files were chosen than the last check was about.
  bool _isOfOthers(api.SmallerFiles said) =>
      _chosen != null && _chosen != said.scope;

  List<Widget> _paused(api.SmallerFiles said, {required bool isAdmin}) => [
    SettingsDetailRow(
      title: _title,
      detail: 'Paused: ${_progress(said)}',
      trailing: isAdmin
          ? AppButton(
              label: 'Resume',
              size: AppButtonSize.sm,
              semanticLabel: 'Resume compression',
              busy: _busy,
              onPressed: () => unawaited(
                _run(
                  'resume compression',
                  () => _actions.start(said.turn, SmallerFilesKinds.of(said)),
                ),
              ),
            )
          : _checkButton(said, 'Analyze again'),
    ),
    if (said.hasCopiedFiles) _scopeRow(said),
    if (isAdmin) _again(said),
  ];

  /// A quiet way back to the check, below one that goes on from it. With its
  /// own padding its word stands where the words above do.
  Widget _again(api.SmallerFiles said) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: AppSpacing.s4),
    child: Align(
      alignment: AlignmentDirectional.centerStart,
      child: _checkButton(
        said,
        'Analyze again',
        variant: AppButtonVariant.ghost,
      ),
    ),
  );
}

/// A kind of file with its size, and what would become of it.
class _FoundRow extends StatelessWidget {
  const _FoundRow(this.what, this.becomes);

  final String what;
  final String becomes;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    return Padding(
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.s16,
        vertical: AppSpacing.s8,
      ),
      child: Text.rich(
        TextSpan(
          text: '$what: ',
          children: [
            TextSpan(
              text: becomes,
              style: TextStyle(color: tokens.textSecondary),
            ),
          ],
        ),
        style: AppText.ui.copyWith(color: tokens.textPrimary),
      ),
    );
  }
}

/// So that a narrow screen does not leave "hours" or "saved" alone on a line.
String _onOneLine(String words) => words.replaceAll(' ', '\u00a0');
