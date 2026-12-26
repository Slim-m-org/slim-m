// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A voice channel's calls (design 13, decision 0066): the one on show - who
/// was in when, what happened, what was said - then the calls before it. The
/// idle page and the in-call details panel both show these.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart';

import '../../../../format.dart';
import '../../../channels/providers/channel_by_id_provider.dart';
import '../../../settings/providers/display_preferences.dart';
import '../../providers/call_transcript.dart' show transcriptFocusProvider;
import '../../providers/voice_call_history.dart';
import '../../providers/voice_earlier_calls.dart';
import 'call_fold_link.dart';
import 'call_history_rows.dart';
import 'call_moments_view.dart';
import 'call_section_box.dart';
import 'call_timeline_model.dart';
import 'call_timeline_view.dart';
import 'call_transcript_section.dart';

class CallDetailsSections extends ConsumerWidget {
  const CallDetailsSections({
    super.key,
    required this.channelId,
    required this.now,
    required this.compact,
    required this.onOpenCanvas,
    this.lead = const [],
    this.onFocus,
  });

  final String channelId;

  /// Now, in epoch milliseconds: where a call still going ends for now.
  final int now;
  final bool compact;
  final VoidCallback? onOpenCanvas;

  /// Sections above the calls, spaced the same way.
  final List<Widget> lead;

  /// Runs once a search hit has picked the call to show.
  final VoidCallback? onFocus;

  static api.VoiceCall? _selectedCall(
    List<api.VoiceCall> calls,
    int? selectedAt,
  ) {
    if (calls.isEmpty) return null;
    return calls.firstWhere(
      (c) => c.startedAt == selectedAt,
      orElse: () => calls.first,
    );
  }

  /// The call a search hit for this channel asked to see.
  api.VoiceCall? _focusedCall(WidgetRef ref, List<api.VoiceCall> calls) {
    final focus = ref.watch(transcriptFocusProvider);
    if (focus == null || focus.channelId != channelId) return null;
    return calls
        .where((c) => c.transcriptIds.contains(focus.transcriptId))
        .firstOrNull;
  }

  /// Keeps the call selected once the focus is spent.
  void _adoptFocus(WidgetRef ref, api.VoiceCall call) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      ref.read(selectedVoiceCallProvider(channelId).notifier).state =
          call.startedAt;
      onFocus?.call();
    });
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final history = ref.watch(voiceCallHistoryProvider(channelId));
    // Newest first, so a call still going leads; the pages read after the first follow it.
    final earlier = ref.watch(earlierCallsProvider(channelId));
    final calls = allCalls(
      history.valueOrNull?.calls ?? const <api.VoiceCall>[],
      earlier,
    );
    final selectedAt = ref.watch(selectedVoiceCallProvider(channelId));
    final focused = _focusedCall(ref, calls);
    final shown = focused ?? _selectedCall(calls, selectedAt);
    if (focused != null) _adoptFocus(ref, focused);
    // The call on show has its own section, so the list holds only the rest.
    final rest = [
      for (final call in calls)
        if (call.startedAt != shown?.startedAt) call,
    ];
    // A call still going is never "earlier": picking an older one keeps it on top.
    final running = rest.where((c) => c.ongoing).toList();
    final others = rest.where((c) => !c.ongoing).toList();
    final sections = <Widget>[
      ...lead,
      if (running.isNotEmpty)
        CallSectionBox(
          key: callRunningBoxKey,
          header: const CallSectionHeader(title: 'Running now'),
          body: CallHistoryRows(
            compact: compact,
            calls: running,
            now: now,
            onSelect: (startedAt) =>
                ref.read(selectedVoiceCallProvider(channelId).notifier).state =
                    startedAt,
          ),
        ),
      // History is secondary: a failed load leaves it out rather than stacking a second error under a join failure.
      if (shown != null) ...[
        _LastCall(
          call: shown,
          now: now,
          compact: compact,
          latest: identical(shown, calls.first),
        ),
        _Moments(
          call: shown,
          now: now,
          compact: compact,
          canvasObjectCount: history.valueOrNull?.canvasObjectCount ?? 0,
          onOpenCanvas: onOpenCanvas,
        ),
        if (shown.transcriptIds.isNotEmpty)
          CallTranscriptSection(
            key: ValueKey('transcript-${shown.transcriptIds.join()}'),
            channelId: channelId,
            transcriptIds: shown.transcriptIds,
            compact: compact,
          ),
      ],
      if (others.isNotEmpty)
        _Earlier(
          channelId: channelId,
          calls: others,
          earlier: earlier,
          retentionDays: history.valueOrNull?.retentionDays ?? 30,
          now: now,
          compact: compact,
        ),
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final (i, section) in sections.indexed) ...[
          if (i > 0) const SizedBox(height: AppSpacing.s24),
          section,
        ],
      ],
    );
  }
}

/// Below this the name column and five clock labels no longer fit.
const double _fullTimelineWidth = 520;

class _LastCall extends ConsumerWidget {
  const _LastCall({
    required this.call,
    required this.now,
    required this.compact,
    required this.latest,
  });

  final api.VoiceCall call;
  final int now;
  final bool compact;

  /// The most recent call, rather than one picked from the history.
  final bool latest;

  @override
  Widget build(BuildContext context, WidgetRef ref) =>
      LayoutBuilder(builder: (context, box) => _build(context, ref, box));

  Widget _build(BuildContext context, WidgetRef ref, BoxConstraints box) {
    // The pane shares the window with the chat panel, so its own width decides.
    final compact = this.compact || box.maxWidth < _fullTimelineWidth;
    final model = CallTimelineModel.from(call, now: now);
    final use24 = watchUse24Hour(ref, context);
    String clock(int at) =>
        formatClock(DateTime.fromMillisecondsSinceEpoch(at), use24Hour: use24);
    final day = callDayLabel(call.startedAt, now: now);
    final end = model.ongoing ? 'now' : clock(model.endedAt);
    final detail = compact
        ? '$day · ${formatSpanShort(model.lengthMs)}'
        : '$day · ${clock(model.startedAt)}–$end · '
              '${formatSpan(model.lengthMs)}';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        CallSectionHeader(
          title: model.ongoing
              ? 'This call'
              : latest
              ? 'Last call'
              : 'Call',
          detail: detail,
          trailing: compact ? null : const CallTimelineLegend(),
        ),
        CallTimelineView(model: model, compact: compact),
      ],
    );
  }
}

class _Moments extends StatelessWidget {
  const _Moments({
    required this.call,
    required this.now,
    required this.compact,
    required this.canvasObjectCount,
    required this.onOpenCanvas,
  });

  final api.VoiceCall call;
  final int now;
  final bool compact;
  final int canvasObjectCount;
  final VoidCallback? onOpenCanvas;

  @override
  Widget build(BuildContext context) {
    final moments = CallTimelineModel.from(call, now: now).moments;
    return CallSectionBox(
      key: callMomentsBoxKey,
      header: CallSectionHeader(
        title: 'What happened',
        detail: compact
            ? null
            : '${moments.length} ${moments.length == 1 ? 'moment' : 'moments'}',
      ),
      body: CallScrollBody(
        maxHeight: compact
            ? null
            : callSectionMaxHeight(
                MediaQuery.sizeOf(context).height,
                share: 0.3,
                min: 160,
                max: 300,
              ),
        child: CallMomentsView(
          moments: moments,
          canvasObjectCount: canvasObjectCount,
          onOpenCanvas: onOpenCanvas,
          collapsedTo: compact ? 4 : null,
        ),
      ),
    );
  }
}

class _Earlier extends ConsumerStatefulWidget {
  const _Earlier({
    required this.channelId,
    required this.calls,
    required this.earlier,
    required this.retentionDays,
    required this.now,
    required this.compact,
  });

  final String channelId;
  final List<api.VoiceCall> calls;
  final EarlierCalls earlier;
  final int retentionDays;
  final int now;
  final bool compact;

  @override
  ConsumerState<_Earlier> createState() => _EarlierState();
}

/// Calls the page shows before "Show more", and each press adds.
const _phoneCallsShown = 8;

class _EarlierState extends ConsumerState<_Earlier> {
  int _shown = _phoneCallsShown;

  EarlierCallsController get _controller =>
      ref.read(earlierCallsProvider(widget.channelId).notifier);

  void _showMore() {
    setState(() => _shown += _phoneCallsShown);
    if (_shown >= widget.calls.length && !widget.earlier.done) {
      unawaited(_controller.loadMore());
    }
  }

  @override
  Widget build(BuildContext context) {
    final name =
        ref.watch(channelByIdProvider(widget.channelId)).valueOrNull?.name ??
        'this channel';
    final compact = widget.compact;
    final earlier = widget.earlier;
    final shown = compact ? widget.calls.take(_shown).toList() : widget.calls;
    final more = compact
        ? widget.calls.length > _shown || !earlier.done
        : !earlier.done;
    return CallSectionBox(
      key: callEarlierBoxKey,
      header: CallSectionHeader(
        title: 'Earlier in #$name',
        detail: compact ? null : 'kept ${widget.retentionDays} days',
      ),
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          CallHistoryRows(
            compact: compact,
            calls: shown,
            now: widget.now,
            maxHeight: compact
                ? null
                : callSectionMaxHeight(
                    MediaQuery.sizeOf(context).height,
                    share: 0.4,
                    min: 200,
                    max: 360,
                  ),
            hasMore: !compact && more,
            onNearEnd: earlier.failed ? null : _controller.loadMore,
            onSelect: (startedAt) =>
                ref
                        .read(
                          selectedVoiceCallProvider(widget.channelId).notifier,
                        )
                        .state =
                    startedAt,
          ),
          if (earlier.failed && !compact)
            Padding(
              padding: const EdgeInsets.fromLTRB(
                AppSpacing.s12,
                0,
                AppSpacing.s12,
                AppSpacing.s8,
              ),
              child: CallFoldLink(
                label: 'Could not load earlier calls. Try again',
                onPressed: _controller.loadMore,
              ),
            ),
          if (compact && more)
            Padding(
              padding: const EdgeInsets.fromLTRB(
                AppSpacing.s12,
                0,
                AppSpacing.s12,
                AppSpacing.s8,
              ),
              child: CallFoldLink(
                key: earlierShowMoreKey,
                label: earlier.failed
                    ? 'Could not load earlier calls. Try again'
                    : 'Show more',
                onPressed: _showMore,
              ),
            ),
        ],
      ),
    );
  }
}

const callRunningBoxKey = Key('call-running-box');
const callEarlierBoxKey = Key('call-earlier-box');
const callMomentsBoxKey = Key('call-moments-box');
const earlierShowMoreKey = Key('earlier-calls-show-more');
