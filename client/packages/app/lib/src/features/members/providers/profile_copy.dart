// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Bringing your profile from one Space to another, once and only when asked (decision 0174).
library;

import 'package:flutter/foundation.dart';
import 'package:slimm_api/api.dart';

/// What can fail on its own, in the order a person is told about it.
enum ProfilePart {
  name('display name'),
  pronouns('pronouns'),
  about('about text'),
  colour('colour'),
  picture('picture'),
  banner('banner'),
  tilePicture('call tile picture');

  const ProfilePart(this.label);

  final String label;
}

/// The parts a new account may not send in its first hours.
const profilePictures = {
  ProfilePart.picture,
  ProfilePart.banner,
  ProfilePart.tilePicture,
};

/// "picture", or "display name, picture and banner".
String profilePartsText(Iterable<ProfilePart> parts) {
  final labels = [
    for (final part in ProfilePart.values)
      if (parts.contains(part)) part.label,
  ];
  if (labels.length < 2) return labels.join();
  final last = labels.removeLast();
  return '${labels.join(', ')} and $last';
}

/// A profile as one Space has it: the parts a person may take along, and no others.
///
/// Never the status text, the nickname, roles or links, which belong to that Space.
@immutable
class ProfileSnapshot {
  const ProfileSnapshot({
    required this.userId,
    required this.username,
    required this.displayName,
    this.pronouns,
    this.about,
    this.profileColor,
    this.profileColorRgb,
    this.profileRing = true,
    this.callTile,
    this.callTileRgb,
    this.picture,
    this.banner,
    this.tilePicture,
    this.versions = const {},
    this.unread = const {},
  });

  final String userId;
  final String username;
  final String displayName;
  final String? pronouns;
  final String? about;
  final int? profileColor;
  final int? profileColorRgb;
  final bool profileRing;
  final CallTileGround? callTile;
  final int? callTileRgb;
  final Uint8List? picture;
  final Uint8List? banner;

  /// The call tile's own picture, only where the tile stands on it.
  final Uint8List? tilePicture;

  /// When each picture was set there; a picture that is not set has none.
  final Map<ProfilePart, int> versions;

  /// Pictures that are there and could not be fetched.
  final Set<ProfilePart> unread;

  /// What there is to copy; an empty part leaves the other Space's as it is.
  Set<ProfilePart> get parts => {
    ProfilePart.name,
    if (pronouns?.isNotEmpty ?? false) ProfilePart.pronouns,
    if (about?.isNotEmpty ?? false) ProfilePart.about,
    if (profileColor != null) ProfilePart.colour,
    if (picture != null || unread.contains(ProfilePart.picture))
      ProfilePart.picture,
    if (banner != null || unread.contains(ProfilePart.banner))
      ProfilePart.banner,
    if (tilePicture != null || unread.contains(ProfilePart.tilePicture))
      ProfilePart.tilePicture,
  };
}

/// When each picture of [me] was set.
Map<ProfilePart, int> pictureVersions(Me me) => {
  ProfilePart.picture: ?me.avatarUpdatedAt,
  ProfilePart.banner: ?me.bannerUpdatedAt,
  ProfilePart.tilePicture: ?me.callTilePictureUpdatedAt,
};

/// Reads the caller's own profile through [from], pictures as the bytes they are.
Future<ProfileSnapshot> readOwnProfile(SlimmApi from) async {
  final me = await from.me();
  final unread = <ProfilePart>{};
  Future<Uint8List?> picture(
    ProfilePart part,
    int? version,
    Future<FetchedBytes> Function(String, {int? version}) fetch,
  ) async {
    if (version == null) return null;
    try {
      return (await fetch(me.id, version: version)).bytes;
    } on NotFoundException {
      return null;
    } on ApiException catch (error, stack) {
      reportFailure(LogTag.ui, 'read a profile picture', error, stack);
      unread.add(part);
      return null;
    }
  }

  final onTile = me.callTile == CallTileGround.picture;
  final (avatar, banner, tilePicture) = await (
    picture(ProfilePart.picture, me.avatarUpdatedAt, from.fetchAvatar),
    picture(ProfilePart.banner, me.bannerUpdatedAt, from.fetchBanner),
    picture(
      ProfilePart.tilePicture,
      onTile ? me.callTilePictureUpdatedAt : null,
      from.fetchCallTilePicture,
    ),
  ).wait;
  return ProfileSnapshot(
    userId: me.id,
    username: me.username,
    displayName: me.displayName,
    pronouns: me.pronouns,
    about: me.about,
    profileColor: me.profileColor,
    profileColorRgb: me.profileColorRgb,
    profileRing: me.profileRing,
    callTile: me.callTile,
    callTileRgb: me.callTileRgb,
    picture: avatar,
    banner: banner,
    tilePicture: tilePicture,
    versions: pictureVersions(me),
    unread: unread,
  );
}

/// Writes [parts] of [profile] through [to]; answers the ones that did not go over.
///
/// Every part stands alone, so a picture the other Space refuses loses only itself.
Future<Set<ProfilePart>> writeOwnProfile(
  SlimmApi to,
  ProfileSnapshot profile,
  Set<ProfilePart> parts,
) async {
  final left = <ProfilePart>{};
  Future<void> send(ProfilePart part, Future<Object?> Function() write) async {
    if (!parts.contains(part)) return;
    try {
      await write();
    } on ApiException catch (error, stack) {
      reportFailure(LogTag.ui, 'copy part of the profile', error, stack);
      left.add(part);
    }
  }

  Future<void> upload(
    ProfilePart part,
    Uint8List? bytes,
    Future<Object?> Function(List<int> bytes) write,
  ) async {
    if (bytes != null) return send(part, () => write(bytes));
    if (parts.contains(part) && profile.unread.contains(part)) left.add(part);
  }

  await send(
    ProfilePart.name,
    () => to.updateMe(displayName: profile.displayName),
  );
  await send(
    ProfilePart.pronouns,
    () => to.updateMe(pronouns: profile.pronouns),
  );
  await send(ProfilePart.about, () => to.updateMe(about: profile.about));
  // A Space refuses "picture" before it has one, and its upload puts it on the tile by itself.
  final ground = profile.callTile;
  await send(
    ProfilePart.colour,
    () => to.updateMe(
      profileColor: profile.profileColor,
      profileColorRgb: profile.profileColorRgb,
      profileRing: profile.profileRing,
      callTile: ground == CallTileGround.picture ? null : ground,
      callTileRgb: profile.callTileRgb,
    ),
  );
  await upload(ProfilePart.picture, profile.picture, to.uploadAvatar);
  await upload(ProfilePart.banner, profile.banner, to.uploadBanner);
  await upload(ProfilePart.tilePicture, profile.tilePicture, (bytes) async {
    try {
      return await to.uploadCallTilePicture(bytes);
    } on NotFoundException {
      // A Space from before tile pictures: there is nothing to try again.
      return null;
    }
  });
  return left;
}
