// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Profiles: a public [UserProfile] and the caller's own richer [Me].
///
/// Split out of models.dart purely to stay under this repo's line budget; see
/// that file for how the pieces are recombined into one import.
library;

import 'text_marks.dart';

/// A user's public profile, visible to anyone signed in to the same
/// deployment: the shape returned for another member, never the caller's own
/// richer view.
class UserProfile {
  const UserProfile({
    required this.id,
    required this.username,
    required this.displayName,
    required this.createdAt,
    this.nickname,
    this.accountDisplayName,
    this.avatarUpdatedAt,
    this.bannerUpdatedAt,
    this.roles = const [],
    this.roleIds = const [],
    this.roleColors = const [],
    this.hoistedRoleId,
    this.hoistedRolePosition,
    this.topRolePosition,
    this.isOwner = false,
    this.trial = false,
    this.isImported = false,
    this.timedOutUntil,
    this.voiceMuted = false,
    this.voiceDeafened = false,
    this.statusText,
    this.pronouns,
    this.about,
    this.profileColor,
    this.profileColorRgb,
    this.profileRing = true,
    this.callTile,
    this.callTileRgb,
    this.isBot = false,
    this.isWebhook = false,
    this.inviteCode,
  });

  final String id;
  final String username;

  /// What readers see: [nickname] when an administrator gave this account
  /// one, else the account's own name ([accountDisplayName]).
  final String displayName;

  /// The space-local name an administrator gave this account, or null. See
  /// `docs/decisions/0055-member-nicknames.md`.
  final String? nickname;

  /// The account's own name, whatever [nickname] is. Null on a server older
  /// than nicknames, where [displayName] already is the account's own.
  final String? accountDisplayName;

  /// Unix milliseconds.
  final int createdAt;

  /// When this user's avatar was last set, or null for no avatar, so a caller
  /// must not request one. Passed to [SlimmApi.fetchAvatar] as the version, and
  /// part of a client-side cache key.
  final int? avatarUpdatedAt;

  /// When this user's profile banner image was set, or null for the profile
  /// colour. A cache key beside [SlimmApi.fetchBanner]; null means do not ask.
  final int? bannerUpdatedAt;

  /// Role names, highest position first. Excludes `@everyone`, which every
  /// member holds, so an empty list means "no roles" rather than "no data".
  final List<String> roles;

  /// The same roles as ids, positionally matching [roles].
  ///
  /// Deciding "does this member hold that role" needs these, not the names:
  /// nothing stops two roles sharing a name, and matching by name lights up
  /// both. Empty on a server older than the field, which is why the roles
  /// sheet treats an id it cannot resolve as unknown rather than as unheld.
  final List<String> roleIds;

  /// The same roles' palette colours, positionally matching [roles], null for
  /// a role nobody gave one. Empty on a server older than the field.
  final List<int?> roleColors;

  /// The hoisted role the member pane lists this member under, or null when
  /// none of theirs is hoisted (or the server predates the field). One of
  /// [roleIds] when set.
  final String? hoistedRoleId;

  /// [hoistedRoleId]'s hierarchy position, higher first, so sections order
  /// exactly without `GET /roles`, which needs MANAGE_ROLES.
  final int? hoistedRolePosition;

  /// The position of this member's highest role, or null for none (and on a
  /// server older than the field): where the server's role ladder stands them.
  final int? topRolePosition;

  /// Whether this member is the Space owner, whom nobody else can moderate or
  /// take roles from. Never drawn; it only hides what the server would refuse.
  final bool isOwner;

  /// Whether this is a passwordless trial account.
  final bool trial;

  /// Whether this account stands for somebody from a copied Discord server:
  /// nobody signs in to it. [isBot] and [isWebhook] say what they were there.
  final bool isImported;

  /// When this member's timeout lifts, in Unix milliseconds, or null if they
  /// are not timed out. Already resolved against the clock server-side, so an
  /// elapsed timeout arrives as null rather than as a past deadline.
  final int? timedOutUntil;

  /// Whether a moderator muted them in every call.
  final bool voiceMuted;

  /// Whether a moderator took away their hearing in every call.
  final bool voiceDeafened;

  /// A short free-text status line this member set for themselves, or null
  /// for none - shown in the member pane under the name. Absent (not just
  /// null) on a server older than this field, which a caller must treat as
  /// unknown rather than as "no status".
  final String? statusText;

  /// A short self-described pronoun set ("she/her"), or null if unset. Shown
  /// on the member card beside the `@handle`. Absent (not just null) on a
  /// server older than this field.
  final String? pronouns;

  /// A short "about" line (190 characters), or null if unset. Shown on the
  /// member card under the status line. Absent on a server older than this
  /// field.
  final String? about;

  /// An index into the design system's closed categorical colour set
  /// (`AppCanvasColors.cursors`), or null on a server older than this field -
  /// a caller falls back to a locally computed default in that case, the same
  /// one the server computes for an account that has not chosen one yet.
  final int? profileColor;

  /// A custom colour as 0xRRGGBB that wins over [profileColor], or null for
  /// the preset (and on a server older than this field).
  final int? profileColorRgb;

  /// Whether their card draws a ring in their colour around the picture. True
  /// on a server older than this field, which always drew one.
  final bool profileRing;

  /// What their call tile stands on, or null on a server older than this
  /// field, where it is their colour at full strength.
  final CallTileGround? callTile;

  /// The colour of [CallTileGround.color] as 0xRRGGBB, or null for the
  /// profile colour itself.
  final int? callTileRgb;

  /// Whether this account is a bot rather than a person, which the interface
  /// draws a badge from. False on a server older than this field: an older
  /// deployment has no bots to mistake anyone for, so reading absent as "not a
  /// bot" is accurate there rather than merely safe.
  ///
  /// Says nothing about what the account may do - that is its roles, exactly
  /// as for a person. See `docs/decisions/0028-bot-accounts.md`.
  final bool isBot;

  /// Whether this account is a webhook's principal rather than a person or a
  /// bot, which the interface draws its always-on `Webhook` badge from. False
  /// on a server older than this field: an older deployment has no webhooks
  /// to mistake anyone for, so reading absent as "not a webhook" is accurate
  /// there rather than merely safe. A webhook never appears in the member
  /// list, so this is only ever seen by resolving a message's own author id.
  /// See `docs/decisions/0030-incoming-webhooks.md`.
  final bool isWebhook;

  /// The invite this member registered through, sent only to a caller who
  /// can manage roles, as a sign of a returning account.
  final String? inviteCode;

  factory UserProfile.fromJson(Map<String, dynamic> json) => UserProfile(
        id: json['id'] as String,
        username: json['username'] as String,
        displayName: capCombiningMarks(json['display_name'] as String),
        nickname: _capped(json['nickname']),
        accountDisplayName: json['account_display_name'] as String?,
        createdAt: json['created_at'] as int,
        avatarUpdatedAt: json['avatar_updated_at'] as int?,
        bannerUpdatedAt: json['banner_updated_at'] as int?,
        // Absent on a server older than the roles field is not the same as a
        // member holding none, but both render no badge, so empty reads either.
        roles: (json['roles'] as List<dynamic>?)?.cast<String>() ?? const [],
        roleIds:
            (json['role_ids'] as List<dynamic>?)?.cast<String>() ?? const [],
        roleColors: [
          for (final colour in json['role_colors'] as List<dynamic>? ?? [])
            colour is int ? colour : null,
        ],
        hoistedRoleId: json['hoisted_role_id'] as String?,
        hoistedRolePosition: json['hoisted_role_position'] as int?,
        topRolePosition: json['top_role_position'] as int?,
        isOwner: json['is_owner'] as bool? ?? false,
        trial: json['trial'] as bool? ?? false,
        isImported: json['is_imported'] as bool? ?? false,
        timedOutUntil: json['timed_out_until'] as int?,
        voiceMuted: json['voice_muted'] as bool? ?? false,
        voiceDeafened: json['voice_deafened'] as bool? ?? false,
        statusText: _capped(json['status_text']),
        pronouns: json['pronouns'] as String?,
        about: _capped(json['about']),
        profileColor: json['profile_color'] as int?,
        profileColorRgb: json['profile_color_rgb'] as int?,
        profileRing: json['profile_ring'] as bool? ?? true,
        callTile: CallTileGround.fromWire(json['call_tile']),
        callTileRgb: json['call_tile_rgb'] as int?,
        isBot: json['is_bot'] as bool? ?? false,
        isWebhook: json['is_webhook'] as bool? ?? false,
        inviteCode: json['invite_code'] as String?,
      );

  /// Value equality so a `.select`ed [UserProfile] (see
  /// `providers/user_profiles.dart`'s `AuthorResolution`) compares by field,
  /// not by the fresh instance a re-resolve constructs even when the server
  /// sent back the exact same fields.
  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is UserProfile &&
          id == other.id &&
          username == other.username &&
          displayName == other.displayName &&
          nickname == other.nickname &&
          accountDisplayName == other.accountDisplayName &&
          isBot == other.isBot &&
          isWebhook == other.isWebhook &&
          createdAt == other.createdAt &&
          avatarUpdatedAt == other.avatarUpdatedAt &&
          bannerUpdatedAt == other.bannerUpdatedAt &&
          hoistedRoleId == other.hoistedRoleId &&
          hoistedRolePosition == other.hoistedRolePosition &&
          topRolePosition == other.topRolePosition &&
          isOwner == other.isOwner &&
          trial == other.trial &&
          isImported == other.isImported &&
          timedOutUntil == other.timedOutUntil &&
          voiceMuted == other.voiceMuted &&
          voiceDeafened == other.voiceDeafened &&
          statusText == other.statusText &&
          pronouns == other.pronouns &&
          about == other.about &&
          profileColor == other.profileColor &&
          profileColorRgb == other.profileColorRgb &&
          profileRing == other.profileRing &&
          callTile == other.callTile &&
          callTileRgb == other.callTileRgb &&
          inviteCode == other.inviteCode &&
          _listEquals(roles, other.roles) &&
          _listEquals(roleIds, other.roleIds) &&
          _listEquals(roleColors, other.roleColors));

  @override
  int get hashCode => Object.hash(
        id,
        username,
        displayName,
        nickname,
        createdAt,
        avatarUpdatedAt,
        bannerUpdatedAt,
        hoistedRoleId,
        hoistedRolePosition,
        timedOutUntil,
        statusText,
        pronouns,
        about,
        profileColor,
        profileColorRgb,
        inviteCode,
        Object.hashAll(roles),
        Object.hashAll(roleIds),
        Object.hashAll(roleColors),
        Object.hash(
          topRolePosition,
          isOwner,
          trial,
          isImported,
          voiceMuted,
          voiceDeafened,
          accountDisplayName,
          isBot,
          isWebhook,
          profileRing,
          callTile,
          callTileRgb,
        ),
      );
}

/// Element-wise list equality, since `List` itself only compares by
/// reference; kept minimal here rather than pulling in `package:collection`
/// for one call site.
bool _listEquals<T>(List<T> a, List<T> b) {
  if (identical(a, b)) return true;
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

/// What a member's call tile stands on, their own choice and the same for
/// everybody in the call.
enum CallTileGround {
  /// Their banner: the picture, else the soft wash of their colour a card has.
  banner,

  /// One full colour.
  color,

  /// The theme's own surface.
  plain;

  /// Null when absent; a value from a newer server reads as [banner], the default.
  static CallTileGround? fromWire(Object? wire) =>
      wire == null ? null : values.asNameMap()[wire] ?? CallTileGround.banner;
}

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

  /// Same meaning as [UserProfile.avatarUpdatedAt].
  final int? avatarUpdatedAt;

  /// Same meaning as [UserProfile.bannerUpdatedAt].
  final int? bannerUpdatedAt;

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
      );
}

List<String> _strings(Object? json) => ((json as List<dynamic>?) ?? const [])
    .map((v) => v as String)
    .toList(growable: false);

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

String? _capped(Object? text) =>
    text == null ? null : capCombiningMarks(text as String);
