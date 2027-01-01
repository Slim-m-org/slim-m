// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The band across the top of a profile card: the person's banner image, or
/// their profile colour when they have none.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart';

import '../../../providers/bounded_image_decode.dart';
import '../../../widgets/image_decode.dart';
import '../providers/member_presence.dart' show memberProfileOverridesProvider;
import '../providers/profile_colour.dart';
import 'banner_picture.dart';

/// Width over height of the band on every surface.
const double kProfileBannerAspect = 4;

/// Width over height of the picture a person crops and uploads. Taller than
/// the band, because apps up to 0.171 draw all of it.
const double kProfileBannerCropAspect = 3;

/// The widest a banner is decoded for, in logical pixels: a card is never wider.
const double _decodeWidth = 520;

/// The no-image band for [colour] on a card of [surface]: the colour washed
/// over the surface, nudged off it when the two would read as one.
Decoration profileBandDecoration(Color colour, Color surface) =>
    // Translucent rather than blended with a token, so it takes whatever surface the card is.
    _downwards(_bandTones(colour, surface));

/// The same wash filling a whole box under text: solid over [surface], and
/// held back only as far as [text] needs to read on it.
Decoration profileWashDecoration(Color colour, Color surface, Color text) =>
    _downwards([
      for (final tone in _bandTones(colour, surface))
        tintUnderText(
          base: surface,
          tint: Color.alphaBlend(tone, surface),
          text: text,
        ),
    ]);

List<Color> _bandTones(Color colour, Color surface) {
  final tone = nudgeForContrast(colour, surface, minRatio: 2);
  return [tone.withValues(alpha: 0.45), tone.withValues(alpha: 0.3)];
}

Decoration _downwards(List<Color> colours) => BoxDecoration(
  gradient: LinearGradient(
    begin: Alignment.topCenter,
    end: Alignment.bottomCenter,
    colors: colours,
  ),
);

class ProfileBanner extends StatelessWidget {
  const ProfileBanner({
    super.key,
    required this.userId,
    required this.bannerUpdatedAt,
    required this.colour,
    this.height,
  });

  final String userId;

  /// Null draws the colour alone, and asks for nothing.
  final int? bannerUpdatedAt;

  /// Drawn when there is no image, and under it while it loads.
  final Color? colour;

  /// A fixed height for a thumbnail; null keeps the shared banner shape at any width.
  final double? height;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final fill = switch (colour) {
      final colour? => DecoratedBox(
        decoration: profileBandDecoration(colour, tokens.surfaceRaised),
        child: const SizedBox.expand(),
      ),
      null => ColoredBox(color: tokens.surfaceSunken),
    };
    final updatedAt = bannerUpdatedAt;
    final band = ExcludeSemantics(
      child: updatedAt == null
          ? fill
          : BannerPicture(
              userId: userId,
              updatedAt: updatedAt,
              image: (bytes) =>
                  SizedPicture(bytes, width: decodeEdge(context, _decodeWidth)),
              fallback: fill,
            ),
    );
    final fixed = height;
    if (fixed != null) {
      return SizedBox(height: fixed, width: double.infinity, child: band);
    }
    return AspectRatio(aspectRatio: kProfileBannerAspect, child: band);
  }
}

/// The band for a member's card, in their profile colour (or the preset their
/// disc falls back to) until they set an image.
///
/// Reads the live profile edits first: the roster snapshot a card is opened
/// from never refetches on a banner or colour change.
class MemberProfileBanner extends ConsumerWidget {
  const MemberProfileBanner({super.key, required this.profile});

  final api.UserProfile profile;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final live =
        ref.watch(
          memberProfileOverridesProvider.select((m) => m[profile.id]),
        ) ??
        profile;
    return ProfileBanner(
      userId: live.id,
      bannerUpdatedAt: live.bannerUpdatedAt,
      colour: profileColourOfUser(live) ?? defaultProfileColour(live.id),
    );
  }
}
