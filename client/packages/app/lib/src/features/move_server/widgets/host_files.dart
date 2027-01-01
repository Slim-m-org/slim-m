// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Which files come along when there is not enough room for all of them.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' show HostFiles, HostMove;
import 'package:slimm_design_system/design_system.dart';

import '../../../format.dart';
import '../../host/providers/host.dart';
import '../../host/widgets/host_action.dart';
import '../../host/widgets/open_host_page.dart';
import '../../settings/widgets/settings_section_header.dart';

/// The copy starts, or goes on, with the choice.
class HostFileChoice extends ConsumerStatefulWidget {
  const HostFileChoice(this.move, {super.key, this.optimizeFiles = false});

  final HostMove move;

  /// What was chosen before the start; a copy that goes on keeps its own.
  final bool optimizeFiles;

  @override
  ConsumerState<HostFileChoice> createState() => _HostFileChoiceState();
}

class _HostFileChoiceState extends ConsumerState<HostFileChoice>
    with HostActionState {
  static const _newest = 'copy the newest files';
  static const _none = 'copy without files';
  static const _plans = 'open the page';

  @override
  Widget build(BuildContext context) {
    final needed = widget.move.counts?.fileBytes;
    final free = widget.move.freeBytes;
    return SettingsSectionCard(
      title: 'Not enough room for all files',
      description: needed == null || free == null
          ? 'All messages are copied either way.'
          : 'They need ${formatByteSize(needed)}, and '
                '${formatByteSize(free)} is free; all messages are copied.',
      topGap: AppSpacing.s20,
      children: [
        SettingsCardBlock(
          gap: 0,
          children: [
            Wrap(
              spacing: AppSpacing.s8,
              runSpacing: AppSpacing.s8,
              children: [
                AppButton(
                  label: 'Newest files',
                  semanticLabel: 'Copy newest files',
                  variant: AppButtonVariant.primary,
                  busy: isRunning(_newest),
                  onPressed: () => unawaited(
                    ask(
                      _newest,
                      () => host.start(
                        HostFiles.newest,
                        optimizeFiles: widget.optimizeFiles,
                      ),
                    ),
                  ),
                ),
                AppButton(
                  label: 'No files',
                  semanticLabel: 'Copy without files',
                  busy: isRunning(_none),
                  onPressed: () =>
                      unawaited(ask(_none, () => host.start(HostFiles.none))),
                ),
                if (!ref.watch(phoneAppProvider))
                  AppButton(
                    label: 'See plans',
                    variant: AppButtonVariant.ghost,
                    trailingIcon: AppIcons.externalLink,
                    busy: isRunning(_plans),
                    onPressed: () => unawaited(
                      ask(_plans, () => openHostPage(context, ref)),
                    ),
                  ),
              ],
            ),
            failureShown(),
          ],
        ),
      ],
    );
  }
}
