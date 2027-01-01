// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The one notice the call stage shows at a time, floated over the band above
/// the stage (docs/design/errors-and-status.md, rule 3).
///
/// The band has the same height with and without a notice, so nothing under it
/// moves. A taller notice hangs over the stage, which moves the controls at the
/// top of a tile out from under it ([StageCover]).
/// Consent to a module hearing the call is not a notice: it stays on for as long
/// as the module does (decision 0105), so `CallAudioBanner` stays in flow.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../widgets/status_pill.dart';
import '../providers/call_roster_gap.dart';
import '../providers/mic_refusals.dart';
import '../providers/voice_controller.dart';
import '../providers/voice_flags.dart';
import '../providers/voice_health.dart';
import 'call_audio_banner.dart';
import 'call_gap_banner.dart';
import 'call_notice.dart';
import 'call_privacy_notices.dart';
import 'call_stage_header.dart';
import 'local_screen_share_banner.dart';
import 'mic_failure_banner.dart';
import 'phone_quality_notice.dart';
import 'poor_connection_banner.dart';
import 'raised_hand_notices.dart';
import 'share_paused_notice.dart';
import 'stage_cover.dart';
import 'voice_reconnect_banner.dart';

/// The call's header with its notice slot; [isDm] leaves out what only a channel has.
class CallStageNotice extends ConsumerStatefulWidget {
  const CallStageNotice({
    super.key,
    required this.channelId,
    required this.isDm,
    required this.banners,
    required this.stage,
  });

  final String? channelId;
  final bool isDm;
  final Widget banners;
  final Widget stage;

  @override
  ConsumerState<CallStageNotice> createState() => _CallStageNoticeState();
}

class _CallStageNoticeState extends ConsumerState<CallStageNotice> {
  final _closed = <String>{};

  VoidCallback _close(String id) =>
      () => setState(() => _closed.add(id));

  /// A refused ask for the microphone says why again, also after the reason was closed.
  void _reopenMic() => setState(
    () => _closed.removeWhere((id) => id.startsWith(micFailureNoticeId)),
  );

  /// Every notice that applies, most urgent first: no sound either way or a wrong list of people, then
  /// what failed, then a step the person still has to take, then the lines that
  /// clear themselves in seconds, and last a connection that is only degraded.
  /// Each one ahead of another ends by itself, has a close or is the person's own to cancel.
  List<CallNotice> _applying() {
    final voice = ref.watch(voiceFlagsProvider);
    final gap = ref.watch(callRosterGapProvider);
    final channelId = widget.channelId;
    return [
      if (voice.rejoining || voice.reconnecting)
        (id: 'reconnect', child: _reconnect(voice, gap)),
      if (gap.selfMissing) lostByServerNotice,
      if (channelId != null) ...[
        ?callListWarningNotice(ref, channelId, _close),
        ?callNobodyHeardNotice(ref, channelId, _close),
      ],
      if (voice.error case final message?)
        (
          id: 'error:$message',
          child: StatusPill(
            severity: BannerSeverity.error,
            message: message,
            onDismiss: ref.read(voiceControllerProvider.notifier).dismissError,
          ),
        ),
      ?micFailureNotice(ref, _close),
      if (voice.awaitingBroadcast)
        (id: 'broadcast', child: const LocalScreenSharePendingBanner()),
      ?sharePausedNotice(ref, voice, _close),
      ?nothingWasSharedNotice(ref, voice),
      ?micSwitchedNotice(ref),
      ?ownHandNotice(ref),
      if (channelId != null && !widget.isDm)
        ?callAudioEndedNotice(ref, channelId),
      ?handNewsNotice(ref),
      if (channelId != null) ?callLeftOutNotice(ref, channelId, _close),
      ?pendingPeersNotice(gap.connecting, _close),
      ?poorConnectionNotice(ref, _close),
      ?phoneQualityNotice(ref),
    ];
  }

  Widget _reconnect(VoiceFlags voice, CallRosterGap gap) =>
      VoiceReconnectBanner(
        mediaDown:
            voice.rejoining ||
            gap.selfMissing ||
            ref.watch(voiceRestartingProvider),
        signalSilent: ref.watch(
          voiceLinkProvider.select((l) => l?.signalSilent ?? false),
        ),
      );

  @override
  Widget build(BuildContext context) {
    ref.listen(micRefusalsProvider, (_, _) => _reopenMic());
    final applying = _applying();
    _closed.retainAll([for (final notice in applying) notice.id]);
    return CallStageHeader(
      channelId: widget.channelId,
      isDm: widget.isDm,
      notice: applying.where((n) => !_closed.contains(n.id)).firstOrNull,
      banners: widget.banners,
      stage: widget.stage,
    );
  }
}
