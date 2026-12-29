// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The people a chip has no room for, each with the buttons that start their
/// unwatched streams, so a crowded stage hides no stream one could watch.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../members/widgets/user_avatar.dart';
import '../providers/voice_flags.dart';
import 'stream_watch_marks.dart';

/// Lists [identities], in that order, as long as they are in the call.
void showStreamWatchSheet(BuildContext context, List<String> identities) {
  unawaited(
    showAppSheet<void>(
      context,
      semanticLabel: 'People in the call',
      builder: (_) => _StreamWatchList(identities: identities),
    ),
  );
}

/// The one button for a person with two unwatched streams where two would
/// cover them; it opens both.
class StreamWatchChoice extends StatelessWidget {
  const StreamWatchChoice({
    super.key,
    required this.identity,
    required this.name,
    this.own = false,
  });

  final String identity;
  final String name;
  final bool own;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    return Center(
      widthFactor: 1,
      heightFactor: 1,
      child: AppTouchHitArea(
        child: FocusableTapTarget(
          key: StreamWatchMark.choiceKeyFor(identity),
          semanticLabel: own
              ? 'Choose which of your streams to show'
              : "Choose which of $name's streams to watch",
          onTap: () => showStreamWatchSheet(context, [identity]),
          builder: (context, focused, hovered) => Container(
            width: StreamWatchMark.height,
            height: StreamWatchMark.height,
            decoration: BoxDecoration(
              color: tokens.surfaceRaised,
              borderRadius: BorderRadius.circular(AppRadii.control),
              border: Border.all(color: tokens.accent),
            ),
            child: Icon(AppIcons.watch, size: 14, color: tokens.accent),
          ),
        ),
      ),
    );
  }
}

class _StreamWatchList extends ConsumerWidget {
  const _StreamWatchList({required this.identities});

  final List<String> identities;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final present = {
      for (final p in ref.watch(voiceParticipantsProvider)) p.identity: p,
    };
    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpacing.s16),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const AppSheetHeader('People in the call'),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: AppSpacing.s16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (final identity in identities)
                  if (present[identity] case final person?)
                    ConstrainedBox(
                      constraints: const BoxConstraints(
                        minHeight: AppSizes.rowTouch,
                      ),
                      child: Row(
                        spacing: AppSpacing.s8,
                        children: [
                          UserAvatar(
                            name: person.name,
                            userId: person.identity,
                            size: AppAvatarSize.s32,
                          ),
                          // The buttons drop under the name where the two do not fit a line.
                          Expanded(
                            child: Wrap(
                              alignment: WrapAlignment.spaceBetween,
                              crossAxisAlignment: WrapCrossAlignment.center,
                              spacing: AppSpacing.s8,
                              runSpacing: AppSpacing.s16,
                              children: [
                                Text(
                                  person.name,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: AppText.body.copyWith(
                                    color: tokens.textPrimary,
                                  ),
                                ),
                                Wrap(
                                  spacing: AppSpacing.s8,
                                  runSpacing: AppSpacing.s16,
                                  children: [
                                    // Closes first: the stream that was asked for is behind this sheet.
                                    for (final mark in streamWatchMarks(
                                      ref,
                                      person,
                                    ))
                                      mark.after(
                                        () => Navigator.of(context).pop(),
                                      ),
                                  ],
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
