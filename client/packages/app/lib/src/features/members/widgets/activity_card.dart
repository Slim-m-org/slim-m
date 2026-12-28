// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What somebody is listening to or playing, one compact row each in one box
/// (decisions 0044 and 0056).
///
/// The profile card and the Settings preview draw the same thing, so what a
/// person previews is what others read. The cover is fetched by this client
/// from Spotify's or Steam's CDN only; [api.PresenceActivity.artUrl] checks the
/// host again here.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart';

import '../providers/presence_activity.dart';
import 'activity_elapsed.dart';
import 'activity_progress.dart' show ActivityProgressBar;

/// How a cover address becomes pixels. Overridden in tests so no network is
/// touched.
final activityArtImageProvider = Provider<ImageProvider Function(String url)>(
  (ref) =>
      (url) => ResizeImage(
        NetworkImage(url),
        width: _artDecodeWidth,
        policy: ResizeImagePolicy.fit,
      ),
);

const _artSide = AppAvatarSize.s36;
const _artDecodeWidth = 144;

class ActivityCard extends StatelessWidget {
  const ActivityCard({super.key, required this.activities, this.actionFor});

  final List<api.PresenceActivity> activities;

  /// What ends an activity's row, such as Play; null for none.
  final Widget? Function(api.PresenceActivity activity)? actionFor;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    return Container(
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        color: tokens.surfaceSunken,
        border: Border.all(color: tokens.borderSubtle),
        borderRadius: BorderRadius.circular(AppRadii.control),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final (index, activity) in activities.indexed) ...[
            if (index > 0)
              Container(
                height: 1,
                margin: const EdgeInsets.symmetric(horizontal: AppSpacing.s8),
                color: tokens.borderSubtle,
              ),
            _ActivityRow(activity: activity, action: actionFor?.call(activity)),
          ],
        ],
      ),
    );
  }
}

class _ActivityRow extends StatelessWidget {
  const _ActivityRow({required this.activity, this.action});

  final api.PresenceActivity activity;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final onSpotify = activity.source == BrandService.spotify.label;
    final line = _line(tokens, onSpotify: onSpotify);
    final progress = activity.progress;
    // A finger's reach around the action already holds 2 of the gap.
    final reach = action != null && AppTouchTargets.of(context);
    return Padding(
      padding: EdgeInsets.symmetric(
        horizontal: AppSpacing.s8,
        vertical: reach ? 6 : AppSpacing.s8,
      ),
      child: Row(
        spacing: AppSpacing.s8,
        children: [
          Expanded(
            child: Tooltip(
              message: [
                describeActivity(activity),
                if (activitySource(activity) case final source?) 'on $source',
              ].join(' '),
              excludeFromSemantics: true,
              child: MergeSemantics(
                child: Row(
                  spacing: AppSpacing.s12,
                  children: [
                    Semantics(
                      label: activityHeading(activity),
                      child: _Cover(activity: activity),
                    ),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            activity.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: AppText.ui.copyWith(
                              color: tokens.textPrimary,
                              fontWeight: AppWeights.medium,
                            ),
                          ),
                          progress == null
                              ? line
                              : ActivityProgressBar(
                                  progress: progress,
                                  leading: line,
                                ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          ?action,
          if (onSpotify)
            const BrandLogo(
              BrandService.spotify,
              key: Key('activity-spotify-mark'),
              size: AppSizes.icon20,
            ),
        ],
      ),
    );
  }

  /// "Steam · 24 min", or "Peach Fuzz · Listening".
  Widget _line(AppTokens tokens, {required bool onSpotify}) {
    final playing = activity.kind == api.ActivityKind.playing;
    final source = activitySource(activity);
    final parts = [
      if (playing) source ?? 'Playing',
      ?activity.subtitle,
      // The Spotify mark at the row's end already says where, and the bar that it is playing.
      if (!playing && !(onSpotify && activity.subtitle != null))
        source ?? 'Listening',
    ].join(' · ');
    if (activity.startedAt case final startedAt? when playing) {
      return ActivityElapsed(startedAt: startedAt, leading: parts);
    }
    return Text(
      parts,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: AppText.caption.copyWith(color: tokens.textSecondary),
    );
  }
}

class _Cover extends ConsumerWidget {
  const _Cover({required this.activity});

  final api.PresenceActivity activity;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final url = activity.artUrl;
    final placeholder = ColoredBox(
      color: tokens.surfaceRaised,
      child: Center(
        child: Icon(
          activityIcon(activity.kind),
          size: AppSizes.icon20,
          color: tokens.textSecondary,
        ),
      ),
    );
    return ExcludeSemantics(
      child: Container(
        key: const Key('activity-cover'),
        width: _artSide,
        height: _artSide,
        clipBehavior: Clip.antiAlias,
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(AppRadii.control),
        ),
        child: url == null
            ? placeholder
            : Image(
                image: ref.watch(activityArtImageProvider)(url),
                fit: BoxFit.cover,
                gaplessPlayback: true,
                errorBuilder: (_, _, _) => placeholder,
                loadingBuilder: (_, child, progress) =>
                    progress == null ? child : placeholder,
              ),
      ),
    );
  }
}
