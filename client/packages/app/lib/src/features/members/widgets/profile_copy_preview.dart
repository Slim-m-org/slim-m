// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A profile from another Space, drawn from what was read there and nothing else.
library;

import 'package:flutter/material.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../../providers/bounded_image_decode.dart';
import '../../../widgets/image_decode.dart';
import '../providers/avatar_subject.dart';
import '../providers/profile_colour.dart';
import '../providers/profile_copy.dart';
import 'profile_banner.dart';
import 'user_avatar.dart';

class ProfileCopyPreview extends StatelessWidget {
  const ProfileCopyPreview({super.key, required this.profile});

  final ProfileSnapshot profile;

  static const _bannerWidth = 520.0;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final colour =
        profileColourOf(
          index: profile.profileColor,
          rgb: profile.profileColorRgb,
        ) ??
        defaultProfileColour(profile.userId);
    final quiet = AppText.caption.copyWith(color: tokens.textSecondary);
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        AspectRatio(
          aspectRatio: kProfileBannerAspect,
          child: ExcludeSemantics(
            child: switch (profile.banner) {
              final bytes? => Image(
                image: SizedPicture(
                  bytes,
                  width: decodeEdge(context, _bannerWidth),
                ),
                fit: BoxFit.cover,
                gaplessPlayback: true,
                errorBuilder: (_, _, _) => _band(colour, tokens),
              ),
              null => _band(colour, tokens),
            },
          ),
        ),
        Padding(
          padding: const EdgeInsets.all(AppSpacing.s12),
          child: Row(
            crossAxisAlignment: _nameAlone
                ? CrossAxisAlignment.center
                : CrossAxisAlignment.start,
            spacing: AppSpacing.s12,
            children: [
              ExcludeSemantics(
                child: UserAvatar.known(
                  name: profile.displayName,
                  userId: profile.userId,
                  avatarUpdatedAt: null,
                  subject: AvatarSubject.person,
                  profileColour: colour,
                  image: switch (profile.picture) {
                    final bytes? => shapedPicture(
                      context,
                      bytes,
                      AppAvatarSize.s40,
                    ),
                    null => null,
                  },
                  size: AppAvatarSize.s40,
                ),
              ),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  spacing: 2,
                  children: [
                    Text(
                      profile.displayName,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AppText.ui.copyWith(
                        color: tokens.textPrimary,
                        fontWeight: AppWeights.semi,
                      ),
                    ),
                    if (profile.pronouns case final pronouns?
                        when pronouns.isNotEmpty)
                      Text(pronouns, style: quiet),
                    if (profile.about case final about? when about.isNotEmpty)
                      Text(
                        about,
                        maxLines: 3,
                        overflow: TextOverflow.ellipsis,
                        style: quiet,
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  bool get _nameAlone =>
      (profile.pronouns ?? '').isEmpty && (profile.about ?? '').isEmpty;

  Widget _band(Color colour, AppTokens tokens) => DecoratedBox(
    decoration: profileBandDecoration(colour, tokens.surfaceRaised),
    child: const SizedBox.expand(),
  );
}
