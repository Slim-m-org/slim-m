// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What fills a call tile behind the avatar, as its owner chose: their
/// banner, a picture of its own, a colour or the plain surface. Nothing else on the tile knows
/// where its background comes from.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart';

import '../../../providers/bounded_image_decode.dart';
import '../../../widgets/cover_resize_image.dart';
import '../../../widgets/image_decode.dart';
import '../../members/providers/avatar_subject.dart';
import '../../members/providers/profile_colour.dart';
import '../../members/providers/user_profiles.dart';
import '../../members/widgets/banner_picture.dart';
import '../../members/widgets/profile_banner.dart';

const Color _white = Color(0xFFFFFFFF);
const Color _black = Color(0xFF000000);

/// A tile's size is rounded up to these before a picture is decoded for it, so
/// a tile that is settling into its place does not decode at every step.
const double _widthStep = 160;
const double _heightStep = 100;

/// One tile's ground and what is legible on it.
class CallTileGroundLook {
  const CallTileGroundLook({
    required this.fill,
    required this.onFill,
    this.isPicture = false,
    this.avatarEdge,
  });

  /// Fills the box it is given.
  final Widget fill;

  /// The text colour for [fill], or for a pill over it when [isPicture].
  final Color onFill;

  /// Whether text needs a pill of its own, the ground being any picture.
  final bool isPicture;

  /// Drawn [avatarEdgeWidth] wider than the avatar, to part it from a ground that may share its colour.
  final Decoration? avatarEdge;
}

/// How far [CallTileGroundLook.avatarEdge] stands out from the avatar.
const double avatarEdgeWidth = 2;

/// Fills its box with the ground [identity] chose and hands [builder] that
/// ground, for the words on it and for covering a camera that has no frame yet.
class CallTileBackdrop extends ConsumerWidget {
  const CallTileBackdrop({
    super.key,
    required this.identity,
    required this.builder,
    this.behindCamera = false,
    this.profile,
  });

  final String identity;

  /// Whether a camera is drawn over this box; its bars then keep the profile
  /// colour, and the ground is left to whatever covers the camera.
  final bool behindCamera;

  /// Whose choice to draw, for a preview of what is being chosen; null looks [identity] up.
  final api.UserProfile? profile;

  final Widget Function(BuildContext context, CallTileGroundLook ground)
  builder;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final profile =
        this.profile ?? ref.watch(userProfileProvider(identity)).valueOrNull;
    final ground = _groundOf(tokens, profile);
    final under = behindCamera
        ? _solid(tokens, profile == null ? null : profileColourOfUser(profile))
        : ground;
    return Stack(
      fit: StackFit.expand,
      children: [under.fill, builder(context, ground)],
    );
  }

  static CallTileGroundLook _groundOf(
    AppTokens tokens,
    api.UserProfile? profile,
  ) {
    final colour = profile == null ? null : profileColourOfUser(profile);
    if (profile == null || colour == null) return _solid(tokens, null);
    return switch (profile.callTile) {
      null => _solid(tokens, colour),
      api.CallTileGround.plain => _plain(tokens),
      api.CallTileGround.color => _solid(
        tokens,
        profileColourOf(rgb: profile.callTileRgb) ?? colour,
      ),
      api.CallTileGround.banner => _picture(
        tokens,
        profile,
        colour,
        banner: profile.bannerUpdatedAt,
      ),
      // A picture taken away while its choice was still on the way leaves the banner.
      api.CallTileGround.picture => _picture(
        tokens,
        profile,
        colour,
        own: profile.callTilePictureUpdatedAt,
        banner: profile.bannerUpdatedAt,
      ),
    };
  }

  static CallTileGroundLook _solid(AppTokens tokens, Color? colour) =>
      CallTileGroundLook(
        fill: ColoredBox(color: colour ?? tokens.surfaceRaised),
        onFill: colour == null
            ? tokens.textPrimary
            : contrastRatio(colour, _white) >= 4.5
            ? _white
            : _black,
      );

  /// Edged, since the surface is close to the stage's own.
  static CallTileGroundLook _plain(AppTokens tokens) => CallTileGroundLook(
    fill: DecoratedBox(
      decoration: BoxDecoration(
        color: tokens.surfaceRaised,
        border: Border.all(color: tokens.borderSubtle),
        borderRadius: BorderRadius.circular(AppRadii.card),
      ),
    ),
    onFill: tokens.textPrimary,
  );

  /// The tile's [own] picture, else the [banner], each by when it was set; without either, the wash.
  static CallTileGroundLook _picture(
    AppTokens tokens,
    api.UserProfile profile,
    Color colour, {
    int? own,
    required int? banner,
  }) {
    final wash = DecoratedBox(
      decoration: profileWashDecoration(
        colour,
        tokens.surfaceRaised,
        tokens.textPrimary,
      ),
    );
    final updatedAt = own ?? banner;
    return CallTileGroundLook(
      fill: updatedAt == null
          ? wash
          : _TilePicture(
              userId: profile.id,
              updatedAt: updatedAt,
              ofCallTile: own != null,
              fallback: wash,
            ),
      onFill: tokens.textPrimary,
      isPicture: updatedAt != null,
      avatarEdge: appAvatarFrame(
        AvatarSubject.of(profile).shape,
        inset: avatarEdgeWidth,
        color: tokens.surfaceRaised,
      ),
    );
  }
}

/// A picture decoded for the tile it covers. A gif stands still here:
/// a full call of moving ones kept a quarter of a desktop core busy.
class _TilePicture extends StatelessWidget {
  const _TilePicture({
    required this.userId,
    required this.updatedAt,
    required this.ofCallTile,
    required this.fallback,
  });

  final String userId;
  final int updatedAt;
  final bool ofCallTile;
  final Widget fallback;

  static double _stepped(double size, double step) =>
      (size / step).ceil() * step;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) => RepaintBoundary(
      // Its own layer, so what moves on the tile does not repaint the picture.
      child: BannerPicture(
        userId: userId,
        updatedAt: updatedAt,
        ofCallTile: ofCallTile,
        image: (bytes) => CoverResizeImage.box(
          BoundedMemoryImage(bytes),
          width: decodeEdge(context, _stepped(box.maxWidth, _widthStep)),
          height: decodeEdge(context, _stepped(box.maxHeight, _heightStep)),
          still: true,
        ),
        fallback: fallback,
      ),
    ),
  );
}
