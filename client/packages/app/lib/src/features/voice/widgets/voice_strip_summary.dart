// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What the collapsed call strip says, and how it makes room for its controls.
library;

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_rtc/rtc.dart';

import '../../members/widgets/user_avatar.dart';
import '../providers/voice_flags.dart';
import 'call_duration.dart';
import 'share_paused_notice.dart';

/// The narrowest the words can be, at text scale 1, before something gives way.
const double _wordsRoom = 116;

/// The room the two faces and their gap take beside the words.
const double _facesRoom = 2 * (AppAvatarSize.s20 + 4) + 6;

/// [summary] beside [controls] while the words still fit, first without the
/// faces and then on a line of their own above the controls.
class VoiceStripRows extends StatelessWidget {
  const VoiceStripRows({
    super.key,
    required this.controlCount,
    required this.summary,
    required this.controls,
  });

  final int controlCount;
  final VoiceStripSummary summary;
  final Widget controls;

  @override
  Widget build(BuildContext context) {
    final button = AppTouchTargets.of(context)
        ? AppSizes.rowTouch
        : AppSizes.rowPointer;
    final words = MediaQuery.textScalerOf(context).scale(_wordsRoom);
    return LayoutBuilder(
      builder: (context, box) {
        final beside = box.maxWidth - button * controlCount;
        if (beside >= words) {
          return Row(
            children: [
              Expanded(
                child: IgnorePointer(
                  child: beside >= words + _facesRoom
                      ? summary
                      : summary.withoutFaces(),
                ),
              ),
              controls,
            ],
          );
        }
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            IgnorePointer(child: summary),
            controls,
          ],
        );
      },
    );
  }
}

/// The press surface's name: where it leads, what is being sent and why a share stalls.
String voiceStripPressLabel(String lead, VoiceFlags voice) => [
  lead,
  if (voice.cameraEnabled || voice.screenSharing) _capitalised(_sending(voice)),
  ?shareStallOf(voice)?.message,
].join('. ');

String _sending(VoiceFlags voice) =>
    switch ((voice.cameraEnabled, voice.screenSharing)) {
      (true, true) => 'camera and sharing',
      (true, false) => 'camera on',
      (false, true) => 'sharing',
      (false, false) => 'audio only',
    };

String _capitalised(String words) =>
    '${words[0].toUpperCase()}${words.substring(1)}';

/// [leading], the channel name, clock and what the call is; drawn over the
/// press surface and left out of semantics, which the button's own label covers.
class VoiceStripSummary extends StatelessWidget {
  const VoiceStripSummary({
    super.key,
    required this.voice,
    required this.leading,
    required this.title,
    this.community,
  });

  VoiceStripSummary withoutFaces() => leading is VoiceStripFaces
      ? VoiceStripSummary(
          voice: voice,
          leading: null,
          title: title,
          community: community,
        )
      : this;

  final VoiceFlags voice;
  final Widget? leading;

  /// The channel's name, in [titleStyle].
  final Widget title;

  /// Leads the second line when the call is in another community.
  final String? community;

  static TextStyle titleStyle(AppTokens tokens) => AppText.caption.copyWith(
    color: tokens.textPrimary,
    fontWeight: AppWeights.medium,
  );

  static TextStyle _communityStyle(AppTokens tokens) =>
      AppText.caption.copyWith(color: tokens.textSecondary);

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final stall = shareStallOf(voice);
    return ExcludeSemantics(
      child: Row(
        children: [
          if (leading case final leading?) ...[
            leading,
            const SizedBox(width: 6),
          ],
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                title,
                Row(
                  children: [
                    if (community case final name?) ...[
                      Flexible(
                        child: Text(
                          name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          textWidthBasis: TextWidthBasis.longestLine,
                          style: _communityStyle(tokens),
                        ),
                      ),
                      Text(' · ', style: _communityStyle(tokens)),
                    ],
                    // The timer gives its room to a stalled share's words on a narrow strip.
                    if (voice.connectedAt case final since? when stall == null)
                      CallDuration(since: since),
                    Flexible(
                      child: Text(
                        // Says what the call is, so no unseen share is a mystery.
                        _subtitle(
                          voice,
                          stall: stall?.label,
                          hasTimer: voice.connectedAt != null && stall == null,
                        ),
                        // A stalled share's words wrap: a cut one says nothing.
                        overflow: stall == null ? TextOverflow.ellipsis : null,
                        style: AppText.micro.copyWith(
                          color: stall != null
                              ? tokens.warnText
                              : voice.screenSharing || voice.cameraEnabled
                              ? tokens.accent
                              : tokens.textSecondary,
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// The first two people in this community's call.
class VoiceStripFaces extends ConsumerWidget {
  const VoiceStripFaces({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final faces = ref.watch(voiceParticipantsProvider.select(_Faces.of)).people;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (final (identity, name, speaking) in faces)
          Padding(
            padding: const EdgeInsets.only(right: 4),
            child: UserAvatar(
              userId: identity,
              name: name,
              size: AppAvatarSize.s20,
              speaking: speaking,
            ),
          ),
      ],
    );
  }
}

/// The two avatars the strip draws, so only their changes rebuild it.
class _Faces {
  _Faces(this.people);

  factory _Faces.of(List<VoiceParticipant> all) =>
      _Faces([for (final p in all.take(2)) (p.identity, p.name, p.isSpeaking)]);

  final List<(String, String, bool)> people;

  @override
  bool operator ==(Object other) =>
      other is _Faces && listEquals(other.people, people);

  @override
  int get hashCode => Object.hashAll(people);
}

/// The separator only exists to sit after the timer; without one it would lead.
String _subtitle(
  VoiceFlags voice, {
  required String? stall,
  required bool hasTimer,
}) {
  if (voice.rejoining || voice.reconnecting) {
    return hasTimer ? ' - reconnecting' : 'Reconnecting';
  }
  if (stall != null) return stall;
  final what = _sending(voice);
  return hasTimer ? ' - $what' : _capitalised(what);
}
