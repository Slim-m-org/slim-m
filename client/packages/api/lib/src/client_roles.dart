// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
library;

import 'dart:async';
import 'models.dart';
import 'client.dart';
import 'client_transport.dart';

/// Role management and channel permission overwrites: the `roles` tag.
///
/// Every mutation here is checked twice server-side: MANAGE_ROLES gates the
/// call at all, and a second check refuses to hand out (or leave assigned) a
/// permission bit the caller does not themselves hold, so a denial here is
/// not something a retry or a different overwrite can talk past.
extension SlimmApiRoles on SlimmApi {
  /// Lists every role. Requires MANAGE_ROLES.
  Future<List<Role>> listRoles() async {
    final json = await send('GET', '/roles');
    return (json as List<dynamic>)
        .map((r) => Role.fromJson(r as Map<String, dynamic>))
        .toList(growable: false);
  }

  /// Creates a role. Requires MANAGE_ROLES. [permissions] must already be a
  /// subset of the caller's own effective permissions. [mentionable]
  /// defaults false, matching every other role's `@[Role Name]` waking
  /// nobody until someone opts it in. [id] is a client UUIDv7 that makes a
  /// retry after a lost reply idempotent.
  Future<Role> createRole({
    required String name,
    required int permissions,
    bool? mentionable,
    String? id,
  }) async {
    final json = await send(
      'POST',
      '/roles',
      body: {
        if (id != null) 'id': id,
        'name': name,
        'permissions': permissions,
        if (mentionable != null) 'mentionable': mentionable,
      },
    );
    return Role.fromJson(json as Map<String, dynamic>);
  }

  /// Renames a role, changes its permissions, and/or its `mentionable` or
  /// `hoist` flag. Requires MANAGE_ROLES. Every field is optional; a field left null
  /// is unchanged, and [clearColor] takes the colour away. [color] is one of the
  /// palette and [colorRgb] any 0xRRGGBB; give one of the two. Refused if a permissions
  /// change would leave the deployment with no administrator, and for a role not
  /// below the caller's highest.
  Future<Role> updateRole({
    required String roleId,
    String? name,
    int? permissions,
    bool? mentionable,
    bool? hoist,
    int? color,
    int? colorRgb,
    bool clearColor = false,
  }) async {
    assert(
      [color != null, colorRgb != null, clearColor].where((x) => x).length < 2,
      'one of the palette, an exact colour or none',
    );
    final json = await send(
      'PATCH',
      '/roles/$roleId',
      body: {
        if (name != null) 'name': name,
        if (permissions != null) 'permissions': permissions,
        if (mentionable != null) 'mentionable': mentionable,
        if (hoist != null) 'hoist': hoist,
        if (color != null || clearColor) 'color': color,
        if (colorRgb != null) 'color_rgb': colorRgb,
      },
    );
    return Role.fromJson(json as Map<String, dynamic>);
  }

  /// Deletes a role. Requires MANAGE_ROLES. Refuses to delete `@everyone`
  /// (exactly one always exists) and refuses if this role is the
  /// deployment's only remaining source of ADMINISTRATOR.
  Future<void> deleteRole(String roleId) =>
      send('DELETE', '/roles/$roleId', expectNoContent: true);

  /// Grants a role to a member. Requires MANAGE_ROLES. Idempotent. Refused if
  /// the role carries a permission the caller does not themselves hold.
  Future<void> assignRole({required String userId, required String roleId}) =>
      send('PUT', '/members/$userId/roles/$roleId', expectNoContent: true);

  /// Revokes a role from a member. Requires MANAGE_ROLES. Idempotent.
  /// Refused if it would leave the deployment with no administrator.
  Future<void> unassignRole({required String userId, required String roleId}) =>
      send('DELETE', '/members/$userId/roles/$roleId', expectNoContent: true);

  /// When each member last posted where the caller can read, as Unix
  /// milliseconds by user id. Requires MANAGE_ROLES; a member who never
  /// posted there is absent.
  Future<Map<String, int>> listMemberActivity() async {
    final json = await send('GET', '/members/activity');
    return {
      for (final entry in (json as List<dynamic>).cast<Map<String, dynamic>>())
        entry['user_id'] as String: entry['last_posted_at'] as int,
    };
  }

  /// When each member was last connected, as Unix milliseconds by user id.
  /// Requires MANAGE_SERVER; a member never seen is absent.
  Future<Map<String, int>> listMemberLastOnline() async {
    final json = await send('GET', '/members/last-online');
    return {
      for (final entry in (json as List<dynamic>).cast<Map<String, dynamic>>())
        if (entry['last_online_at'] is int)
          entry['user_id'] as String: entry['last_online_at'] as int,
    };
  }

  /// Sets the deployment's role order. Requires MANAGE_ROLES. [roleIds] must
  /// name exactly the live non-`@everyone` roles, top to bottom; `@everyone`
  /// never reorders. Refused unless every role that would actually move sits
  /// below the caller's own highest held role - an administrator bypasses
  /// this. [expectedRoleIds] is the order the caller started from; the server
  /// answers 409 when another admin reordered in between.
  Future<List<Role>> reorderRoles(
    List<String> roleIds, {
    List<String>? expectedRoleIds,
  }) async {
    final json = await send(
      'PATCH',
      '/roles/reorder',
      body: {
        'role_ids': roleIds,
        if (expectedRoleIds != null) 'expected_role_ids': expectedRoleIds,
      },
    );
    return (json as List<dynamic>)
        .map((r) => Role.fromJson(r as Map<String, dynamic>))
        .toList(growable: false);
  }

  /// The categories and channels a member holding only `@everyone` and [roleId] sees, trimmed
  /// to what the caller sees. Requires MANAGE_ROLES and a role below the caller's highest.
  Future<RolePreview> previewRole(String roleId) async {
    final json = await send('GET', '/roles/$roleId/preview');
    return RolePreview.fromJson(json as Map<String, dynamic>);
  }

  /// Clears a channel permission overwrite. Requires MANAGE_ROLES in this
  /// channel. Idempotent: clearing one that was never set still succeeds.
  Future<void> deleteChannelOverwrite({
    required String channelId,
    required OverwriteTarget kind,
    required String id,
  }) =>
      send(
        'DELETE',
        '/channels/$channelId/overwrites/${kind.wire}/$id',
        expectNoContent: true,
      );

  /// Every permission overwrite currently set on a channel: the read
  /// [setChannelOverwrite] never had, so an editor can see what it would
  /// replace instead of silently re-granting a deliberate denial. Requires
  /// MANAGE_ROLES in this channel specifically, the same gate
  /// [setChannelOverwrite] uses, and refuses a channel the caller cannot
  /// manage identically to one that does not exist.
  Future<List<ChannelOverwrite>> getChannelOverwrites(String channelId) async {
    final json = await send('GET', '/channels/$channelId/overwrites');
    return ((json as Map<String, dynamic>)['overwrites'] as List<dynamic>)
        .map((o) => ChannelOverwrite.fromJson(o as Map<String, dynamic>))
        .toList(growable: false);
  }

  /// Applies several targets' overwrites in one request, atomically: the
  /// permissions grid's save, batching a pending set of cell changes across
  /// every column rather than one [setChannelOverwrite] call per column.
  /// Same checks as [setChannelOverwrite], run per entry before any of them
  /// land - one entry failing refuses the whole batch. Requires MANAGE_ROLES
  /// in this channel.
  Future<List<ChannelOverwrite>> batchSetChannelOverwrites({
    required String channelId,
    required List<ChannelOverwriteEdit> overwrites,
  }) async {
    final json = await send(
      'PUT',
      '/channels/$channelId/overwrites',
      body: {
        'overwrites': [
          for (final edit in overwrites)
            {
              'kind': edit.kind.wire,
              'id': edit.id,
              'allow': edit.allow,
              'deny': edit.deny,
            },
        ],
      },
    );
    return ((json as Map<String, dynamic>)['overwrites'] as List<dynamic>)
        .map((o) => ChannelOverwrite.fromJson(o as Map<String, dynamic>))
        .toList(growable: false);
  }
}
