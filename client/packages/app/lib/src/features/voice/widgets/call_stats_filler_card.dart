// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The filler words card of the call stats pane: the per-100 summary, then the
/// words as a dense grid, with a filter once the list is long.
library;

import 'package:flutter/material.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart';

import '../../settings/widgets/settings_info_line.dart';
import '../../settings/widgets/settings_meter_row.dart';
import '../../settings/widgets/settings_section_header.dart';
import 'call_stats_format.dart';

class CallStatsFillerCard extends StatefulWidget {
  const CallStatsFillerCard({super.key, required this.fillers});

  final api.CallStatsFillers fillers;

  /// A shorter list is read at a glance, so it gets no filter.
  static const int filterFrom = 8;

  static const Key filterKey = Key('call_stats_filler_filter');

  @override
  State<CallStatsFillerCard> createState() => _State();
}

class _State extends State<CallStatsFillerCard> {
  String _query = '';

  @override
  Widget build(BuildContext context) {
    final all = widget.fillers.phrases;
    final needle = _query.trim().toLowerCase();
    final shown = [
      for (final p in all)
        if (p.phrase.toLowerCase().contains(needle)) p,
    ];
    return SettingsSectionCard(
      title: 'Filler words',
      description:
          'English only, as the transcriber leaves out most ums and uhs.',
      children: [
        SettingsMeterRow(
          label: 'Per 100 words',
          value: formatPace(widget.fillers.per100Words),
        ),
        if (all.length >= CallStatsFillerCard.filterFrom)
          Padding(
            padding: const EdgeInsets.fromLTRB(
              AppSpacing.s16,
              0,
              AppSpacing.s16,
              AppSpacing.s8,
            ),
            child: AppInput(
              key: CallStatsFillerCard.filterKey,
              placeholder: 'Filter words',
              icon: const Icon(AppIcons.search),
              semanticLabel: 'Filter filler words',
              onChanged: (v) => setState(() => _query = v),
            ),
          ),
        if (shown.isEmpty && all.isNotEmpty)
          const SettingsInfoLine('No words match.')
        else
          _Grid(phrases: shown),
      ],
    );
  }
}

class _Grid extends StatelessWidget {
  const _Grid({required this.phrases});

  final List<api.CallStatsPhrase> phrases;

  /// Two columns once each cell has room for a word and its count.
  static const double _twoColumnsFrom = 320;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    return Padding(
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.s16,
        vertical: AppSpacing.s8,
      ),
      child: LayoutBuilder(
        builder: (context, box) {
          final columns = box.maxWidth >= _twoColumnsFrom ? 2 : 1;
          final cell =
              (box.maxWidth - AppSpacing.s24 * (columns - 1)) / columns;
          return Wrap(
            spacing: AppSpacing.s24,
            runSpacing: AppSpacing.s4,
            children: [
              for (final p in phrases)
                SizedBox(
                  width: cell,
                  child: Row(
                    spacing: AppSpacing.s8,
                    children: [
                      Expanded(
                        child: Text(
                          p.phrase,
                          overflow: TextOverflow.ellipsis,
                          style: AppText.caption.copyWith(
                            color: tokens.textPrimary,
                          ),
                        ),
                      ),
                      Text(
                        '${p.count}',
                        style: AppText.caption.copyWith(
                          fontFamily: AppFonts.mono,
                          color: tokens.textSecondary,
                        ),
                      ),
                    ],
                  ),
                ),
            ],
          );
        },
      ),
    );
  }
}
