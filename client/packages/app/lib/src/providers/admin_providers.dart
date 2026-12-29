// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Data for the moderation and administration screens: the reports queue,
/// invite management, roles, and channel permission overwrites.
///
/// Each list is a plain autoDispose future, matching [devicesProvider] and
/// [blocksProvider] in `settings_screen.dart`: nothing here is long-lived
/// state, so a screen refetches on entry and a mutation invalidates the one
/// list it touched.
///
/// The member list for the role-assignment picker is deliberately not here: it
/// is `membersProvider` from `member_presence.dart`, reused rather than
/// redefined, because it is the same `GET /members` page the rail header and
/// member pane already show and a second copy would invalidate independently
/// of theirs.
library;

import 'dart:async';

import 'package:clock/clock.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;

import '../features/channels/providers/channel_permissions.dart';
import '../features/modules/providers/module_offers.dart';
import '../permissions.dart';
import 'emoji_news.dart';
import '../role_ladder.dart';
import '../features/settings/providers/join_gate_providers.dart';
import 'live_events.dart';
import '../features/members/providers/member_presence.dart'
    show channelMembersProvider;
import 'providers.dart';
import '../sync/providers/sync_status.dart';

export 'invites_provider.dart';

/// The caller's own base (deployment-level) permission bitmask, every bit for
/// the Space owner, or 0 while [meProvider] is loading or failed: every gate
/// here reads as "show nothing" rather than "show everything" until proven
/// otherwise.
final myPermissionsProvider = Provider<int>(
  (ref) => ref.watch(_sessionMeProvider)?.heldPermissions ?? 0,
);

/// [meProvider]'s answer only while it is the signed-in account's own: a
/// failed refetch keeps the previous value, which after an account change is
/// somebody else's.
final _sessionMeProvider = Provider<api.Me?>((ref) {
  final me = ref.watch(meProvider).valueOrNull;
  final self = ref.watch(sessionProvider).tokens?.userId;
  return me != null && me.id == self ? me : null;
});

/// Whether the caller's own profile has been read; until then [roleLadderProvider] ranks nobody out.
final ownProfileKnownProvider = Provider<bool>(
  (ref) => ref.watch(_sessionMeProvider) != null,
);

/// Where the caller stands on the role ladder; see [RoleLadder.of].
final roleLadderProvider = Provider<RoleLadder>(
  (ref) => RoleLadder.of(
    ref.watch(_sessionMeProvider),
    permissions: ref.watch(myPermissionsProvider),
  ),
);

/// Everyone removed from the Space, newest first. The only list that still
/// names them: `GET /members` deliberately drops them.
final removedMembersProvider =
    FutureProvider.autoDispose<List<api.SpaceRemoval>>(
      (ref) => ref.watch(apiProvider).listRemovedMembers(),
    );

/// Every bot in the deployment, including revoked ones.
final botsProvider = FutureProvider.autoDispose<List<api.Bot>>((ref) async {
  final botIds = <String>{};
  // A bot connecting or dropping flips its Online state, so the list refetches.
  followLive(
    ref,
    (event) => event is api.PresenceChanged && botIds.contains(event.userId),
  );
  final bots = await ref.watch(apiProvider).listBots();
  botIds.addAll(bots.map((b) => b.userId));
  return bots;
});

/// A command prefix no live bot holds, offered when creating a bot.
final suggestedBotPrefixProvider = FutureProvider.autoDispose<String>(
  (ref) => ref.watch(apiProvider).suggestedBotPrefix(),
);

/// Every webhook in the deployment, newest first.
final webhooksProvider = FutureProvider.autoDispose<List<api.Webhook>>((ref) {
  // A bot can make and revoke webhooks too, while this list is open.
  followLive(ref, (event) => event is api.WebhooksChanged);
  return ref.watch(apiProvider).listWebhooks();
});

/// Every role.
final rolesProvider = FutureProvider.autoDispose<List<api.Role>>(
  (ref) => ref.watch(apiProvider).listRoles(),
);

/// [rolesProvider]'s list where it carries every role's bits, and null where it has none yet or
/// the server narrowed it to the columns of a channel's permission grid.
final fullRolesProvider = Provider.autoDispose<List<api.Role>?>((ref) {
  final mine = ref.watch(myPermissionsProvider);
  if (!mine.hasPermission(Perm.manageRoles) &&
      !mine.hasPermission(Perm.viewModerationHistory)) {
    return null;
  }
  return ref.watch(rolesProvider).valueOrNull;
});

/// Every permission overwrite currently set on one channel: what the
/// permissions grid renders as tri-state cells. Invalidated below alongside
/// [channelPermissionsProvider] whenever an [api.OverwriteChanged] names
/// this channel.
final channelOverwritesProvider = FutureProvider.autoDispose
    .family<List<api.ChannelOverwrite>, String>(
      (ref, channelId) =>
          ref.watch(apiProvider).getChannelOverwrites(channelId),
    );

/// A category's own overwrites (decision 0064); requires MANAGE_ROLES.
final categoryOverwritesProvider = FutureProvider.autoDispose
    .family<List<api.ChannelOverwrite>, String>(
      (ref, categoryId) =>
          ref.watch(apiProvider).getCategoryOverwrites(categoryId),
    );

/// Whether a sub-category's overwrites follow its parent (decision 0120);
/// null for a top-level category, which follows nothing.
final categoryOverwritesSyncedProvider = FutureProvider.autoDispose
    .family<bool?, String>(
      (ref, categoryId) async =>
          (await ref.watch(apiProvider).getCategoryOverwriteSet(categoryId))
              .synced,
    );

/// Whether a channel's overwrites follow its category.
final channelOverwritesSyncedProvider = FutureProvider.autoDispose
    .family<bool, String>(
      (ref, channelId) async =>
          (await ref.watch(apiProvider).getChannelOverwriteSet(channelId))
              .synced,
    );

/// Refetches [rolesProvider] and [meProvider] when a role's own definition
/// changes or a member's assignment does: either can change what a role
/// means for whoever is looking at this screen right now, and the caller's
/// own permissions besides. Watched by `HomeShell` for the whole session -
/// its only watch site used to be [RolesScreen], a MANAGE_ROLES-gated modal
/// never co-mounted with any consumer of what this invalidates, so for an
/// ordinary user none of it ever ran and a permission revoked mid-session
/// stayed visibly offered until renavigation. [RolesScreen] keeps its own
/// watch as documentation of the dependency, not as the thing keeping this
/// alive.
///
/// Also, with [refreshPermissionsAfterReconnect] and
/// [timeoutExpiryWatcherProvider] beside it, the one place
/// [channelPermissionsProvider] and [myVisibleChannelsProvider] are
/// invalidated - see
/// docs/decisions/0011-per-channel-permissions.md. A role or role-assignment
/// change invalidates both bare, since either can change what the caller can
/// do (and see) in every channel at once; a self [api.MemberTimeoutChanged]
/// does the same and additionally refreshes [meProvider], closing the gap
/// where a moderator timed out mid-session kept a stale reading until some
/// unrelated refetch, and an [api.OwnerChanged] naming the caller, who now
/// holds every permission, does the same; an [api.OverwriteChanged]
/// invalidates only the one channel's permissions it names, plus the visible
/// list, since an overwrite can grant or revoke VIEW_CHANNEL and so change
/// the list's membership - and, if [channelOverwritesProvider] is already
/// mounted for that channel (its editor is open), that too, so a change from
/// elsewhere never leaves the editor showing a stale allow/deny pair.
final roleChangeWatcherProvider = Provider.autoDispose<void>((ref) {
  final selfId = ref.read(sessionProvider).tokens?.userId;
  final sub = ref
      .read(liveEventsProvider)
      .listen((event) => _applyRoleEvent(ref, event, selfId));
  ref.onDispose(() => unawaited(sub.cancel()));
});

void _applyRoleEvent(Ref ref, Object event, String? selfId) {
  if (event is api.RoleChanged || event is api.MemberRoleChanged) {
    _onRoleChanged(ref, event);
  } else if (event is api.SpaceSettingsChanged) {
    refreshModuleOffers(ref.container);
  } else if (movesOwnPermissions(event, selfId)) {
    ref.invalidate(meProvider);
    ref.invalidate(channelPermissionsProvider);
    _refreshVisibleChannels(ref);
    if (ref.exists(rolesProvider)) ref.invalidate(rolesProvider);
  } else if (event is api.JoinGateChanged &&
      (event.userId == null || event.userId == selfId)) {
    ref.invalidate(channelPermissionsProvider);
    _refreshVisibleChannels(ref);
    if (ref.exists(spaceRulesProvider)) ref.invalidate(spaceRulesProvider);
  } else if (event is api.OverwriteChanged) {
    _onOverwriteChanged(ref, event);
  }
}

/// Whether [event] moves what [selfId] may do without any role or overwrite changing.
bool movesOwnPermissions(Object event, String? selfId) => switch (event) {
  api.MemberTimeoutChanged(:final userId) ||
  api.OwnerChanged(:final userId) => userId == selfId,
  _ => false,
};

/// Refetches what a role change, timeout or hand-off missed while the socket was down would have
/// moved: the caller's own permissions and ladder place, every channel's, and the role list.
void refreshPermissionsAfterReconnect(Ref ref) {
  ref.invalidate(meProvider);
  ref.invalidate(channelPermissionsProvider);
  _refreshVisibleChannels(ref);
  refreshModuleOffers(ref.container);
  if (ref.exists(rolesProvider)) ref.invalidate(rolesProvider);
}

/// Refetches what a timeout withheld once it runs out: the server sends no
/// event then, so the bits fetched during it would otherwise stay stale.
///
/// Armed again by every answer that still reports a timeout, so a device clock
/// that runs ahead of the server's keeps asking until the server agrees.
final timeoutExpiryWatcherProvider = Provider.autoDispose<void>((ref) {
  Timer? expiry;
  ref.onDispose(() => expiry?.cancel());
  ref.listen(meProvider, (_, me) {
    if (me.isLoading || me.hasError) return;
    expiry?.cancel();
    final until = me.valueOrNull?.timedOutUntil;
    if (until == null) return;
    final left = until - clock.now().millisecondsSinceEpoch;
    final wait = left > 0 ? Duration(milliseconds: left) : timeoutRecheckFloor;
    expiry = Timer(wait, () {
      ref.invalidate(meProvider);
      ref.invalidate(channelPermissionsProvider);
    });
  }, fireImmediately: true);
});

/// The shortest wait before a timeout that still reads as running is asked about again.
@visibleForTesting
var timeoutRecheckFloor = const Duration(seconds: 1);

// ref.invalidate on a never-watched provider mounts and fetches it.
void _refreshVisibleChannels(Ref ref) {
  if (ref.exists(myVisibleChannelsProvider)) {
    ref.invalidate(myVisibleChannelsProvider);
  }
}

void _onRoleChanged(Ref ref, Object event) {
  ref.invalidate(rolesProvider);
  ref.invalidate(meProvider);
  ref.invalidate(channelPermissionsProvider);
  _refreshVisibleChannels(ref);
  // A module-permission grant/revoke publishes RoleChanged too.
  refreshModuleOffers(ref.container);
  if (event is api.RoleChanged &&
      ref.exists(roleModulePermissionsProvider(event.roleId))) {
    ref.invalidate(roleModulePermissionsProvider(event.roleId));
  }
  if (ref.exists(allRoleModulePermissionsProvider)) {
    ref.invalidate(allRoleModulePermissionsProvider);
  }
}

void _onOverwriteChanged(Ref ref, api.OverwriteChanged event) {
  final id = event.channelId;
  ref.invalidate(channelPermissionsProvider(id));
  if (ref.exists(channelOverwritesProvider(id))) {
    ref.invalidate(channelOverwritesProvider(id));
  }
  if (ref.exists(channelOverwritesSyncedProvider(id))) {
    ref.invalidate(channelOverwritesSyncedProvider(id));
  }
  // An overwrite can grant or revoke view, so who the channel lists is now wrong.
  if (ref.exists(channelMembersProvider(id))) {
    ref.invalidate(channelMembersProvider(id));
  }
  _refreshVisibleChannels(ref);
}

/// Every custom emoji in the deployment, oldest first.
///
/// The one list, not the administration screen's own: `customEmojiIndexProvider`
/// in `emoji_catalog_provider.dart` reads it too, so uploading or removing one
/// here is what makes the next message render (or stop rendering) it. Two
/// providers over `GET /emoji` would leave a freshly uploaded emoji
/// unrenderable until relaunch.
final customEmojiProvider = FutureProvider.autoDispose<List<api.CustomEmoji>>((
  ref,
) {
  ref.watch(syncResyncProvider);
  // Another manager or a bot can change the set at any time.
  ref.watch(emojiNewsProvider);
  final read = ref.watch(apiProvider).listCustomEmoji();
  ref.read(emojiNewsProvider.notifier).reading(read);
  return read;
});

/// The Space usage analytics toggle and, while it is on, its stats. Off by
/// default; see `docs/decisions/0008-space-analytics.md` and
/// `screens/admin/analytics_screen.dart`.
final spaceAnalyticsProvider = FutureProvider.autoDispose<api.SpaceAnalytics>(
  (ref) => ref.watch(apiProvider).spaceAnalytics(),
);

/// The message retention window in days, `0` meaning keep forever - the
/// default, and what every deployment keeps until an admin sets one.
final spaceRetentionProvider = FutureProvider.autoDispose<int>(
  (ref) => ref.watch(apiProvider).spaceMessageRetentionDays(),
);

/// The per-channel canvas object cap, applied to every client. The default a
/// deployment keeps until an admin sets one is 20000; see
/// `screens/admin/canvas_cap_section.dart`.
final spaceCanvasCapProvider = FutureProvider.autoDispose<int>(
  (ref) => ref.watch(apiProvider).spaceCanvasObjectCap(),
);

/// The screen-share resolution ceiling, applied to every client's own
/// capture and publish parameters - see `screen_share_control.dart`. The
/// default a deployment keeps until an admin sets one is 2160; see
/// `screens/admin/screen_share_cap_section.dart`.
final spaceScreenShareCeilingProvider = FutureProvider.autoDispose<int>(
  (ref) => ref.watch(apiProvider).spaceScreenShareMaxHeight(),
);

/// The space's codec preference and bitrate cap, `GET /space/video-limits`.
final spaceAfkProvider = FutureProvider.autoDispose<api.SpaceAfk>(
  (ref) => ref.watch(apiProvider).spaceAfk(),
);

final spaceVideoLimitsProvider =
    FutureProvider.autoDispose<api.SpaceVideoLimits>(
      (ref) => ref.watch(apiProvider).spaceVideoLimits(),
    );

/// Whether this space unfurls pasted links, `GET /space/link-previews`.
final spaceLinkPreviewsProvider = FutureProvider.autoDispose<bool>((ref) {
  followLive(ref, (event) => event is api.SpaceSettingsChanged);
  return ref.watch(apiProvider).spaceLinkPreviews();
});

/// The admin's attachment size limit beside the operator's ceiling,
/// `GET /space/attachment-limit`. Members read the limit in force from
/// `/version`; see `screens/admin/attachment_limit_section.dart`.
final spaceAttachmentLimitProvider =
    FutureProvider.autoDispose<api.SpaceAttachmentLimit>(
      (ref) => ref.watch(apiProvider).spaceAttachmentLimit(),
    );

/// The photo compression settings, `GET /space/media-compression`.
final spaceMediaCompressionProvider =
    FutureProvider.autoDispose<api.SpaceMediaCompression>(
      (ref) => ref.watch(apiProvider).spaceMediaCompression(),
    );

/// Operator-visible storage usage and sweep health, `GET /space/storage`.
/// Always computed - unlike [spaceAnalyticsProvider] there is no toggle. See
/// `screens/admin/storage_screen.dart`.
final spaceStorageProvider = FutureProvider.autoDispose<api.SpaceStorage>(
  (ref) => ref.watch(apiProvider).fetchSpaceStorage(),
);

/// A live `GET /metrics` scrape: request latency by route, request volume by
/// rate-limit class, SQLite pool occupancy, and resident memory. See
/// `screens/admin/server_metrics_screen.dart`.
final serverMetricsProvider = FutureProvider.autoDispose<api.ServerMetrics>(
  (ref) => ref.watch(apiProvider).fetchServerMetrics(),
);

/// The module marketplace's index, plus which of those modules (if any) this
/// space has already installed - fetched together so a browse list can show
/// each entry's install state in one round trip. See
/// `docs/decisions/0021-modules-and-the-dock.md` and
/// `screens/admin/dock_screen.dart`.
class DockCatalog {
  const DockCatalog({
    required this.entries,
    required this.installed,
    this.sections = const [],
    this.sourcesFailed = false,
  });

  /// The official source's modules.
  final List<api.DockIndexEntry> entries;
  final List<api.InstalledDockModule> installed;

  /// One per community source, each loaded on its own so a broken one shows
  /// its own error and leaves the rest of the Dock alone (decision 0046).
  final List<DockSourceSection> sections;

  /// True when the source list itself could not be read.
  final bool sourcesFailed;

  /// The install record for [moduleId], or null when it is not installed.
  api.InstalledDockModule? installedFor(String moduleId) =>
      installed.where((m) => m.id == moduleId).firstOrNull;
}

/// One community source and what it lists, or that it could not be read.
class DockSourceSection {
  const DockSourceSection({
    required this.source,
    required this.entries,
    this.failed = false,
  });

  final api.DockSource source;
  final List<api.DockIndexEntry> entries;
  final bool failed;
}

final dockCatalogProvider = FutureProvider.autoDispose<DockCatalog>((
  ref,
) async {
  final client = ref.watch(apiProvider);
  final (entries, installed, sources) = await (
    client.listDockModules(),
    client.listInstalledDockModules(),
    _communitySources(client),
  ).wait;
  final communitySources = sources ?? const <api.DockSource>[];
  final sourcesFailed = sources == null;
  final sections = await Future.wait([
    for (final source in communitySources) _loadSection(client, source),
  ]);
  return DockCatalog(
    entries: entries,
    installed: installed,
    sections: sections,
    sourcesFailed: sourcesFailed,
  );
});

/// The non-official sources, or null when the list could not be read.
Future<List<api.DockSource>?> _communitySources(api.SlimmApi client) async {
  try {
    return [
      for (final s in await client.listDockSources())
        if (!s.official) s,
    ];
  } catch (error, stack) {
    api.reportFailure(
      api.LogTag.ui,
      'list the community module sources',
      error,
      stack,
    );
    return null;
  }
}

Future<DockSourceSection> _loadSection(
  api.SlimmApi client,
  api.DockSource source,
) async {
  try {
    final entries = await client.listDockModules(source: source.id);
    return DockSourceSection(source: source, entries: entries);
  } catch (error, stack) {
    api.reportFailure(
      api.LogTag.ui,
      "list a module source's modules",
      error,
      stack,
    );
    return DockSourceSection(source: source, entries: const [], failed: true);
  }
}

/// One module's full manifest, fetched only once its row is opened - see
/// `screens/admin/dock_module_sheet.dart`.
final dockManifestProvider = FutureProvider.autoDispose
    .family<api.DockManifest, String>(
      (ref, moduleId) => ref.watch(apiProvider).getDockModule(moduleId),
    );

/// A community source's copy of one module's manifest.
final dockSourceManifestProvider = FutureProvider.autoDispose
    .family<api.DockManifest, ({String moduleId, String source})>(
      (ref, key) => ref
          .watch(apiProvider)
          .getDockModule(key.moduleId, source: key.source),
    );

/// The manifest provider for a module opened from [source], where null is the
/// official source.
AutoDisposeFutureProvider<api.DockManifest> dockManifestFor(
  String moduleId,
  String? source,
) => source == null
    ? dockManifestProvider(moduleId)
    : dockSourceManifestProvider((moduleId: moduleId, source: source));

/// Every module-scoped permission any installed module currently declares -
/// the catalog a role editor lists alongside the fixed permission bitmask.
/// See `docs/decisions/0021-modules-and-the-dock.md`.
final modulePermissionsProvider =
    FutureProvider.autoDispose<List<api.ModulePermission>>(
      (ref) => ref.watch(apiProvider).listModulePermissions(),
    );

/// Every role's module permissions, keyed by role id, read in one request.
/// A server older than that route answers 404, so this falls back to one read per role.
final allRoleModulePermissionsProvider =
    FutureProvider.autoDispose<Map<String, List<api.GrantedModulePermission>>>((
      ref,
    ) async {
      final client = ref.watch(apiProvider);
      try {
        return await client.listAllRoleModulePermissions();
      } on api.NotFoundException catch (e, st) {
        api.AppLog.swallowed(api.LogTag.net, 'Bulk role grants missing', e, st);
        final roles = await ref.watch(rolesProvider.future);
        final grants = await Future.wait([
          for (final role in roles) client.listRoleModulePermissions(role.id),
        ]);
        return {for (var i = 0; i < roles.length; i++) roles[i].id: grants[i]};
      }
    });

/// The module permissions one role currently holds.
final roleModulePermissionsProvider = FutureProvider.autoDispose
    .family<List<api.GrantedModulePermission>, String>(
      (ref, roleId) => ref.watch(apiProvider).listRoleModulePermissions(roleId),
    );
