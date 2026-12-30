// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Who is in the call, as a row of small pictures in a full screen view's header.
library;

import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_rtc/rtc.dart';

import '../../members/widgets/user_avatar.dart';
import '../providers/call_arrivals.dart';
import '../providers/hand_news.dart';
import '../providers/voice_flags.dart';
import 'call_arrivals_notice.dart';
import 'call_facts.dart';

const double _size = AppAvatarSize.s24;
const double _gap = AppSpacing.s8;

/// The most room kept beside a long title, enough for a few pictures.
const double _stripReserve = 128;
const int _most = 10;

/// From here a title and a notice both have room to read.
const double _bothFrom = 420;

/// A header's title with the call beside it, in whatever room the title leaves.
class FullscreenHeaderTitle extends ConsumerWidget {
  const FullscreenHeaderTitle({
    super.key,
    required this.title,
    this.noticeInline = false,
  });

  final Widget title;

  /// Where the header is all there is above an embed, the notice takes the pictures' place instead of covering it.
  final bool noticeInline;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final speaking =
        noticeInline &&
        (ref.watch(
              callArrivalsProvider.select(
                (a) => a.joined.isNotEmpty || a.left.isNotEmpty,
              ),
            ) ||
            ref.watch(handNewsProvider.select((n) => n.people.isNotEmpty)));
    final pictures = ref.watch(
      voiceSilentRosterProvider.select(
        (roster) => roster.where((p) => !p.isSpeechSynth).length,
      ),
    );
    // A call of two needs no more than two pictures' room, and the title gets the rest.
    final reserve = speaking
        ? _stripReserve
        : math.min(_stripReserve, pictures * (_size + _gap) - _gap);
    return LayoutBuilder(
      builder: (context, box) {
        // Too narrow for both, the title steps aside for the few seconds the notice is up.
        final yields = speaking && box.maxWidth < _bothFrom;
        final titleMax = yields
            ? 0.0
            : math.min(
                box.maxWidth - AppSpacing.s12,
                math.max(
                  box.maxWidth - reserve - AppSpacing.s12,
                  box.maxWidth * 0.6,
                ),
              );
        const strip = CallPeopleStrip();
        return Row(
          children: [
            ConstrainedBox(
              constraints: BoxConstraints(maxWidth: math.max(0, titleMax)),
              child: title,
            ),
            SizedBox(width: yields ? 0 : AppSpacing.s12),
            Expanded(
              child: Align(
                alignment: Alignment.centerRight,
                child: noticeInline
                    ? const CallArrivalsNotice(inline: true, idle: strip)
                    : strip,
              ),
            ),
          ],
        );
      },
    );
  }
}

/// As many people as fit, then "+N"; nothing where not even two would.
class CallPeopleStrip extends ConsumerWidget {
  const CallPeopleStrip({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final people = [
      for (final p in ref.watch(voiceSilentRosterProvider))
        if (!p.isSpeechSynth) p,
    ];
    return LayoutBuilder(
      builder: (context, box) {
        final room = math.min(_most, (box.maxWidth + _gap) ~/ (_size + _gap));
        if (people.isEmpty || room < math.min(2, people.length)) {
          return const SizedBox.shrink();
        }
        final shown = people.length <= room ? people.length : room - 1;
        return Row(
          key: const Key('call-people-strip'),
          mainAxisSize: MainAxisSize.min,
          spacing: _gap,
          children: [
            for (final person in people.take(shown))
              _Person(key: ValueKey(person.identity), person: person),
            if (shown < people.length) _More(people: people.sublist(shown)),
          ],
        );
      },
    );
  }
}

class _Person extends ConsumerWidget {
  const _Person({super.key, required this.person});

  final VoiceParticipant person;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final speaking = ref.watch(participantSpeakingProvider(person.identity));
    final words = [
      person.name,
      for (final fact in person.callFacts) fact.word.toLowerCase(),
    ].join(', ');
    final glyph = person.callGlyph;
    return Tooltip(
      message: words,
      excludeFromSemantics: true,
      child: SizedBox.square(
        dimension: _size,
        child: Stack(
          clipBehavior: Clip.none,
          children: [
            Opacity(
              opacity: person.vouchedFor ? 1 : unvouchedOpacity,
              child: UserAvatar(
                name: person.name,
                userId: person.identity,
                size: _size,
                speaking: speaking,
                semanticLabel: speaking ? '$words, speaking' : words,
              ),
            ),
            if (glyph != null)
              Positioned(
                right: -AppSpacing.s4,
                bottom: -AppSpacing.s4,
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: tokens.surfaceRaised,
                    shape: BoxShape.circle,
                  ),
                  child: Padding(
                    padding: const EdgeInsets.all(2),
                    child: Icon(
                      glyph,
                      size: AppSpacing.s8 + 2,
                      color: tokens.textSecondary,
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _More extends StatelessWidget {
  const _More({required this.people});

  final List<VoiceParticipant> people;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final names = people.map((p) => p.name).join(', ');
    return Tooltip(
      message: names,
      excludeFromSemantics: true,
      child: Semantics(
        container: true,
        label: '${people.length} more in the call: $names',
        excludeSemantics: true,
        child: SizedBox.square(
          dimension: _size,
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: tokens.surfaceRaised,
              shape: BoxShape.circle,
            ),
            child: Center(
              child: Text(
                '+${people.length}',
                style: AppText.micro.copyWith(color: tokens.textPrimary),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
