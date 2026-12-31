// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The caller's own account as the server describes it to them: [Me] and the
/// permissions it resolves to.
library;

import 'models_users.dart' show CallTileGround, UserProfile;
import 'text_marks.dart';

/// The caller's own profile plus their effective base (deployment-level)
/// permissions.
///
/// Base permissions ignore any per-channel overwrite. They are a UI nicety
/// for deciding what to show; every write is still re-authorized server-side
/// from scratch regardless of what this says.
class Me {
  const Me({
    required this.id,
    required this.username,
    required this.displayName,
    required this.createdAt,
    required this.permissions,
    this.avatarUpdatedAt,
    this.bannerUpdatedAt,
    this.callTilePictureUpdatedAt,
    this.keepsCallTilePicture = false,
    this.timedOutUntil,
    this.timeoutReason,
    this.statusText,
    this.pronouns,
    this.about,
    this.profileColor,
    this.profileColorRgb,
    this.profileRing = true,
    this.callTile,
    this.callTileRgb,
    this.presenceVisibility,
    this.isOwner = false,
    this.trial = false,
    this.newAccountSecondsLeft,
    this.topRolePosition,
    this.reportsRoleLadder = false,
    this.roles = const [],
    this.roleIds = const [],
    this.roleColors = const [],
    this.roleColorsRgb = const [],
  });

  final String id;
  final String username;
  final String displayName;

  /// Unix milliseconds.
  final int createdAt;

  /// The raw permission bitmask; see the server's `Permissions` type for what
  /// each bit means.
  final int permissions;

  /// The caller's role names, ids and colours; same meaning and order as on
  /// [UserProfile]. Empty from a server that predates them.
  final List<String> roles;
  final List<String> roleIds;
  final List<int?> roleColors;
  final List<int?> roleColorsRgb;

  /// Same meaning as [UserProfile.avatarUpdatedAt].
  final int? avatarUpdatedAt;

  /// Same meaning as [UserProfile.bannerUpdatedAt].
  final int? bannerUpdatedAt;

  /// Same meaning as [UserProfile.callTilePictureUpdatedAt].
  final int? callTilePictureUpdatedAt;

  /// Whether the server keeps a picture for a call tile at all; false from one
  /// older than it, which refuses [CallTileGround.picture].
  final bool keepsCallTilePicture;

  /// When the caller's own timeout lifts, or null.
  ///
  /// [permissions] already has the timeout subtracted, so a UI hiding actions
  /// on a missing bit needs no separate rule; this is what lets it say why
  /// rather than leaving somebody with a dead composer and no explanation.
  final int? timedOutUntil;

  /// Why the caller was timed out, or null if they are not timed out, or the
  /// moderator left no reason. Self-view only: the server never puts this on
  /// [UserProfile], which other members can read.
  final String? timeoutReason;

  /// The caller's own status line; same meaning as [UserProfile.statusText].
  final String? statusText;

  /// Same meaning as [UserProfile.pronouns].
  final String? pronouns;

  /// Same meaning as [UserProfile.about].
  final String? about;

  /// Same meaning as [UserProfile.profileColor].
  final int? profileColor;

  /// Same meaning as [UserProfile.profileColorRgb].
  final int? profileColorRgb;

  /// Same meaning as [UserProfile.profileRing].
  final bool profileRing;

  /// Same meaning as [UserProfile.callTile]; null means the server cannot keep one.
  final CallTileGround? callTile;

  /// Same meaning as [UserProfile.callTileRgb].
  final int? callTileRgb;

  /// The caller's own stored presence choice: online, away, dnd or hidden.
  /// Null from a server that predates the field. Self-view only.
  final String? presenceVisibility;

  /// Whether the caller is the Space owner, who stands above every role.
  final bool isOwner;

  /// Whether the caller is a passwordless trial account; see [keepTrialAccount].
  final bool trial;

  /// Seconds the caller is still held to the new account limits, counted from
  /// when the server answered, or null when they are not.
  final int? newAccountSecondsLeft;

  /// The position of the caller's highest role, or null for none: where the
  /// server's role ladder stands them. Null too on a server older than it.
  final int? topRolePosition;

  /// Whether the server reports the role ladder at all; false from one older
  /// than it, which enforces none.
  final bool reportsRoleLadder;

  factory Me.fromJson(Map<String, dynamic> json) => Me(
        id: json['id'] as String,
        username: json['username'] as String,
        displayName: capCombiningMarks(json['display_name'] as String),
        createdAt: json['created_at'] as int,
        permissions: json['permissions'] as int,
        avatarUpdatedAt: json['avatar_updated_at'] as int?,
        bannerUpdatedAt: json['banner_updated_at'] as int?,
        callTilePictureUpdatedAt: json['call_tile_picture_updated_at'] as int?,
        keepsCallTilePicture: json.containsKey('call_tile_picture_updated_at'),
        timedOutUntil: json['timed_out_until'] as int?,
        timeoutReason: json['timeout_reason'] as String?,
        statusText: _capped(json['status_text']),
        pronouns: json['pronouns'] as String?,
        about: _capped(json['about']),
        profileColor: json['profile_color'] as int?,
        profileColorRgb: json['profile_color_rgb'] as int?,
        profileRing: json['profile_ring'] as bool? ?? true,
        callTile: CallTileGround.fromWire(json['call_tile']),
        callTileRgb: json['call_tile_rgb'] as int?,
        presenceVisibility: json['presence_visibility'] as String?,
        isOwner: json['is_owner'] as bool? ?? false,
        trial: json['trial'] as bool? ?? false,
        newAccountSecondsLeft: json['new_account_seconds_left'] as int?,
        topRolePosition: json['top_role_position'] as int?,
        reportsRoleLadder: json.containsKey('is_owner'),
        roles: _strings(json['roles']),
        roleIds: _strings(json['role_ids']),
        roleColors: ((json['role_colors'] as List<dynamic>?) ?? const [])
            .map((c) => c as int?)
            .toList(growable: false),
        roleColorsRgb: ((json['role_colors_rgb'] as List<dynamic>?) ?? const [])
            .map((c) => c as int?)
            .toList(growable: false),
      );
}

/// The caller's own resolved permissions: the bitmask and the name of every
/// set bit, deployment-wide or in one channel.
class OwnPermissions {
  const OwnPermissions({
    required this.permissions,
    required this.names,
    this.channelId,
  });

  final int permissions;
  final List<String> names;

  /// The channel the answer is scoped to; null for the deployment-wide one.
  final String? channelId;

  factory OwnPermissions.fromJson(Map<String, dynamic> json) => OwnPermissions(
        permissions: json['permissions'] as int,
        names: _strings(json['names']),
        channelId: json['channel_id'] as String?,
      );
}

List<String> _strings(Object? json) => ((json as List<dynamic>?) ?? const [])
    .map((v) => v as String)
    .toList(growable: false);

String? _capped(Object? text) =>
    text == null ? null : capCombiningMarks(text as String);
