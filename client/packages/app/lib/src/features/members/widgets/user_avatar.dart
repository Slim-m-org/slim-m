// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The one avatar for a person: their picture or initials, and optionally
/// their presence dot, resolved from the same providers on every surface.
library;

import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../../providers/app_lifecycle.dart';
import '../providers/avatar_bytes.dart';
import '../providers/avatar_subject.dart';
import '../providers/avatar_version.dart';
import '../providers/presence_devices.dart';
import '../providers/presence_view.dart';
import '../providers/profile_colour_key.dart';
import '../providers/user_profiles.dart';
import '../../../widgets/image_decode.dart';
import 'profile_colour.dart';

/// [bytes] decoded for an avatar drawn at [size].
ImageProvider avatarPicture(
  BuildContext context,
  Uint8List bytes,
  double size,
) {
  // 3x the painted pixels, floored at a 2x ratio for a compositor that scales without telling Flutter; the 512px source affords it. See decodeEdge.
  final edge = decodeEdge(context, size, minRatio: 2, oversample: 3);
  return ResizeImage(
    MemoryImage(bytes),
    width: edge,
    height: edge,
    policy: ResizeImagePolicy.fit,
  );
}

/// A person's picture, or their initials when they have none (or no [userId]:
/// a deleted account), at one of the [AppAvatarSize] steps.
///
/// A bot or a webhook is square, and no caller picks the shape: it comes from
/// [userId], or on [UserAvatar.known] from the required [AvatarSubject].
///
/// [presence] adds the dot from [presenceForProvider], the single answer the
/// footer, the rows and the card all share; leave it off where the dot would
/// only repeat something beside it. It needs at least [AppAvatarSize.s24].
///
/// The picture's cache key and the initials disc's colour come from the
/// signed-in user's own profile for oneself, and from [userProfileProvider]
/// for anybody else. A caller that already holds the version
/// ([UserAvatar.known]) skips that lookup, and passes [profileColour] when it
/// holds that too.
class UserAvatar extends ConsumerWidget {
  const UserAvatar({
    super.key,
    required this.name,
    required this.userId,
    this.size = AppAvatarSize.s36,
    this.presence = false,
    this.badge,
    this.speaking = false,
    this.ringColor,
    this.semanticLabel,
    this.speakingLabel = 'speaking',
    this.image,
    this.profileColour,
    this.surfaceColor,
  }) : subject = null,
       _known = null,
       _posted = false;

  const UserAvatar.known({
    super.key,
    required this.name,
    required this.userId,
    required int? avatarUpdatedAt,
    required AvatarSubject this.subject,
    this.size = AppAvatarSize.s36,
    this.presence = false,
    this.badge,
    this.speaking = false,
    this.ringColor,
    this.semanticLabel,
    this.speakingLabel = 'speaking',
    this.image,
    this.profileColour,
    this.surfaceColor,
  }) : _known = (avatarUpdatedAt,),
       _posted = false;

  /// The picture and name one webhook or bot post was made under, never an
  /// account's own.
  const UserAvatar.posted({
    super.key,
    required this.name,
    required this.size,
    this.image,
  }) : userId = null,
       presence = false,
       badge = null,
       speaking = false,
       ringColor = null,
       semanticLabel = null,
       speakingLabel = 'speaking',
       profileColour = null,
       surfaceColor = null,
       subject = null,
       _known = null,
       _posted = true;

  final String name;

  /// Null for a deleted or never-attributed author: renders initials only.
  final String? userId;
  final double size;
  final bool presence;

  /// Drawn in the presence dot's place; [presence] is then not shown or looked up.
  final AppAvatarBadge? badge;
  final bool speaking;
  final Color? ringColor;
  final String? semanticLabel;

  /// How the accessible name reads the [speaking] ring.
  final String speakingLabel;

  /// A picture that is not this person's own, such as a linked account's; skips the avatar lookup.
  final ImageProvider? image;

  /// The person's profile colour, which their initials disc is a deep shade
  /// of. Null looks it up, or on [UserAvatar.known] takes the id's preset.
  final Color? profileColour;

  /// The surface under the avatar, when not the base one; see [AppAvatar.surfaceColor].
  final Color? surfaceColor;

  /// Who it is, where the caller already knows; null looks it up.
  final AvatarSubject? subject;

  final (int?,)? _known;
  final bool _posted;

  /// What a square shows with no picture: a bot's initials, or a mark for a
  /// webhook, whose name is whatever its post claimed.
  Widget? _placeholder(BuildContext context, AvatarSubject subject) {
    if (subject == AvatarSubject.person && !_posted) return null;
    final color = Theme.of(context).extension<AppTokens>()!.textSecondary;
    if (subject == AvatarSubject.webhook) {
      return Icon(
        AppIcons.code,
        size: math.min(AppSizes.icon20, size * 0.6),
        color: color,
      );
    }
    final initials = initialsFor(name);
    if (initials.isEmpty) return null;
    return Text(
      initials,
      style: AppText.code.copyWith(
        fontSize: AppAvatarGeometry(size).initialsFontSize,
        fontWeight: AppWeights.medium,
        height: 1,
        color: color,
      ),
    );
  }

  /// One colour per person: theirs, else the preset the server would give them.
  Color? _tint(WidgetRef ref, String? id, AppAvatarShape shape) {
    if (profileColour != null || id == null) return profileColour;
    if (shape != AppAvatarShape.circle) return null;
    final key = _known != null || image != null
        ? null
        : ref.watch(profileColourKeyProvider(id));
    return profileColourOf(index: key?.index, rgb: key?.rgb) ??
        defaultProfileColour(id);
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final id = userId;
    final AvatarSubject who =
        subject ??
        (id == null
            ? AvatarSubject.person
            : ref.watch(avatarSubjectProvider(id)));
    final shape = _posted ? AppAvatarShape.square : who.shape;
    final version = id == null || image != null
        ? null
        : _known != null
        ? _known.$1
        : ref.watch(avatarVersionProvider(id));
    ImageProvider? picture = image;
    // A null version is the server's "no avatar", so asking would only 404.
    if (picture == null && id != null && version != null) {
      final bytes = ref
          .watch(avatarBytesProvider((userId: id, updatedAt: version)))
          .valueOrNull;
      if (bytes != null) {
        picture = avatarPicture(context, bytes, size);
      }
    }
    final avatar = AppAvatar(
      name: name,
      // The id, so one person keeps one colour across every name form and every rename; see AppAvatar.tintKey.
      tintKey: id,
      tintColor: _tint(ref, id, shape),
      image: picture,
      size: size,
      shape: shape,
      badge: badge,
      status: presence && badge == null && id != null
          ? ref.watch(presenceForProvider(id))
          : null,
      mobileOnly: presence && badge == null && id != null
          ? ref.watch(memberMobileOnlyProvider(id))
          : false,
      speaking: speaking,
      ringColor: ringColor,
      semanticLabel: semanticLabel,
      speakingLabel: speakingLabel,
      placeholder: _placeholder(context, who),
      surfaceColor: surfaceColor,
    );
    // The ring's pulse is a ticker; a hidden window should not run it, but an unfocused one is still watched.
    return TickerMode(
      enabled: !speaking || ref.watch(appVisibleProvider),
      child: avatar,
    );
  }
}
