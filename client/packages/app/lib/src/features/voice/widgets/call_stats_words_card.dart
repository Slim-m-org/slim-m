// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The Filler words card: the per-100 summary, then the caller's own words in
/// two dense columns with a live search and a fillers-only filter.
library;

import 'package:flutter/material.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart';

import '../../settings/widgets/settings_meter_row.dart';
import '../../settings/widgets/settings_section_header.dart';
import 'call_stats_format.dart';

/// One word's row height; a settings meter row is 56.
const _rowHeight = 28.0;

/// The most rows shown before the list scrolls.
const _visibleRows = 8;

class CallStatsWordsCard extends StatefulWidget {
  const CallStatsWordsCard({super.key, required this.fillers, this.vocabulary});

  static const searchKey = Key('call-stats-words-search');

  final api.CallStatsFillers fillers;
  final List<api.CallStatsWord>? vocabulary;

  @override
  State<CallStatsWordsCard> createState() => _CallStatsWordsCardState();
}

class _CallStatsWordsCardState extends State<CallStatsWordsCard> {
  final _search = TextEditingController();
  bool _fillersOnly = false;

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  List<api.CallStatsWord> get _words {
    final vocabulary = widget.vocabulary;
    return vocabulary != null && vocabulary.isNotEmpty
        ? vocabulary
        : [
            for (final p in widget.fillers.phrases)
              api.CallStatsWord(word: p.phrase, count: p.count, filler: true),
          ];
  }

  List<api.CallStatsWord> _shown() {
    final query = _search.text.trim().toLowerCase();
    return [
      for (final w in _words)
        if ((!_fillersOnly || w.filler) &&
            (query.isEmpty || w.word.contains(query)))
          w,
    ];
  }

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final shown = _shown();
    return SettingsSectionCard(
      title: 'Filler words',
      description:
          'English only, as the transcriber leaves out most ums and uhs.',
      children: [
        SettingsMeterRow(
          label: 'Per 100 words',
          value: formatPace(widget.fillers.per100Words),
        ),
        SettingsCardBlock(
          gap: AppSpacing.s8,
          children: [
            AppInput(
              key: CallStatsWordsCard.searchKey,
              controller: _search,
              placeholder: 'Search your words',
              semanticLabel: 'Search your words',
              size: AppInputSize.sm,
              icon: Icon(
                AppIcons.search,
                size: AppSizes.icon16,
                color: tokens.textSecondary,
              ),
              onChanged: (_) => setState(() {}),
            ),
            AppSegmentedControl.fill(
              semanticLabel: 'Which words to list',
              options: const [
                AppSegmentedOption(label: 'All words'),
                AppSegmentedOption(label: 'Fillers'),
              ],
              selectedIndex: _fillersOnly ? 1 : 0,
              onSegmentSelected: (i) => setState(() => _fillersOnly = i == 1),
            ),
            if (shown.isEmpty)
              Text(
                'No words match.',
                style: AppText.caption.copyWith(color: tokens.textSecondary),
              )
            else
              _WordGrid(words: shown),
          ],
        ),
      ],
    );
  }
}

class _WordGrid extends StatelessWidget {
  const _WordGrid({required this.words});

  final List<api.CallStatsWord> words;

  @override
  Widget build(BuildContext context) {
    final pairs = (words.length + 1) ~/ 2;
    return ConstrainedBox(
      constraints: const BoxConstraints(maxHeight: _rowHeight * _visibleRows),
      child: ListView.builder(
        shrinkWrap: true,
        itemExtent: _rowHeight,
        itemCount: pairs,
        itemBuilder: (_, i) => Row(
          spacing: AppSpacing.s16,
          children: [
            Expanded(child: _WordCell(word: words[i * 2])),
            Expanded(
              child: i * 2 + 1 < words.length
                  ? _WordCell(word: words[i * 2 + 1])
                  : const SizedBox.shrink(),
            ),
          ],
        ),
      ),
    );
  }
}

class _WordCell extends StatelessWidget {
  const _WordCell({required this.word});

  final api.CallStatsWord word;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    return Row(
      spacing: AppSpacing.s8,
      children: [
        Expanded(
          child: Text(
            word.word,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: AppText.ui.copyWith(
              color: word.filler ? tokens.accent : tokens.textPrimary,
              fontWeight: word.filler ? AppWeights.semi : null,
            ),
          ),
        ),
        Text(
          '${word.count}',
          style: AppText.caption.copyWith(
            fontFamily: AppFonts.mono,
            color: tokens.textSecondary,
          ),
        ),
      ],
    );
  }
}
