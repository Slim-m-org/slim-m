// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The left rail: server header, search, direct messages, every channel
/// category, and the signed-in user's footer bar.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:slimm_api/api.dart' show SessionEnd;
import 'package:slimm_data/data.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../../action_labels.dart';
import '../../../permissions.dart';
import '../providers/channel_order_controller.dart';
import '../providers/dms.dart';
import '../../../providers/providers.dart';
import '../../../providers/store_stream.dart';
import '../../../providers/sync_controller.dart';
import '../../../sync/providers/sync_failure.dart';
import '../../../routing/routes.dart';
import '../../accounts/providers/account_services.dart' show signOutVia;
import '../../accounts/widgets/sign_out_confirm.dart';
import '../../admin_setup/widgets/owner_checklist.dart';
import 'channel_rail_failure.dart';
import 'channel_rail_foreign_notice.dart';
import 'channel_rail_frame.dart';
import 'channel_rail_refused_notice.dart';
import 'channel_rail_selection_marker.dart';
import 'channel_rail_sections.dart';
import 'dm_rail_section.dart';
import '../../palette/widgets/command_palette.dart';
import '../../../widgets/context_menu_region.dart';
import '../../../widgets/menu_host.dart';
import '../../../widgets/pointer_hold.dart';
import 'create_category_sheet.dart';
import 'create_channel_sheet.dart';
import 'rail_notes_button.dart';
import 'rail_participant_drag.dart';
import 'rail_pending_order.dart';
import 'rail_place_physics.dart';

/// The channel id in [path], or null when [path] is not a channel route.
///
/// Only the first segment: `/channels/<channel>/m/<message>` is that channel.
String? channelIdInPath(String path) {
  const prefix = '${Routes.channels}/';
  if (!path.startsWith(prefix)) return null;
  final id = path.substring(prefix.length).split('/').first;
  return id.isEmpty ? null : id;
}

/// The channel [router] shows now; unlike [selectedChannelId], readable from a sheet or overlay.
String? routedChannelId(GoRouter router) =>
    channelIdInPath(router.routerDelegate.currentConfiguration.uri.path);

/// Whether the channel rail is at its full width, or at
/// [ChannelRail.compactWidth]. `RailDragHandle` flips it at the rail's edge.
///
/// The owner asked for compaction "the way Slack does it": the same rail a
/// little narrower, never a strip of stacked icons. So compact keeps every
/// channel name; only the width and the footer's name line give way.
///
/// In-memory only, like the layout state around it: it resets to full width
/// on every fresh launch.
final channelRailExpandedProvider = StateProvider<bool>((ref) => true);

/// Below this search-field width the Ctrl+K keycaps are dropped; at
/// [ChannelRail.compactWidth] they left room for three letters of Search.
const double _searchHintMinWidth = 200;

/// The route the router puts a channel id into; read here to highlight the
/// selected row, and by [HomeShell] to decide which pane to show.
///
/// Only valid under a `RouteBase.builder` subtree. A dialog, sheet or overlay
/// pushed on the root navigator must read [channelIdInPath] off
/// `GoRouter.of(context).state` instead, or [GoRouterState.of] throws a
/// [GoError], which is an `Error` and so escapes every `on ...Exception` catch.
String? selectedChannelId(BuildContext context) => channelIdInPath(
  // A menu's host context sits outside every route, where only the router knows.
  ModalRoute.of(context) == null
      ? GoRouter.of(context).state.uri.path
      : GoRouterState.of(context).uri.path,
);

class ChannelRail extends ConsumerStatefulWidget {
  const ChannelRail({super.key, this.scrollController, this.markerLayerKey});

  /// The rail's own surface, whose colour lets a background picture through.
  static const surfaceKey = Key('channel-rail-surface');

  /// Set only by [CompactChannelRailDrawer]: an owned controller it reads
  /// and moves directly once the drawer's first frame lands, to restore the
  /// offset a `Drawer`'s own disposal on close would otherwise reset, and to
  /// scroll the selection into view if that restored offset predates it - a
  /// channel picked while the drawer was closed, say. The docked layouts
  /// pass nothing and keep the scroll view's own implicit controller; they
  /// are never disposed, and snapping a manual scroll back to the selection
  /// there would fight ordinary browsing.
  final ScrollController? scrollController;

  /// Set alongside [scrollController]: [SelectionMarkerLayerState.selectedRect]
  /// is the selected row's position in the scroll view's own content
  /// coordinates, already computed for the marker bar - reused here rather
  /// than a second row-geometry mechanism.
  final GlobalKey<SelectionMarkerLayerState>? markerLayerKey;

  /// The design's measured width at expanded layouts.
  static const double expandedWidth = 248;

  /// Unspecified by the ChatScreen spec (which only covers expanded width);
  /// kept at the app's prior medium-width value.
  static const double mediumWidth = 240;

  /// The compact rail: every channel name still fits beside its glyph at
  /// this width, and [RailUserFooter] drops its name line to keep every
  /// control. See [channelRailExpandedProvider].
  static const double compactWidth = 200;

  @override
  ConsumerState<ChannelRail> createState() => _ChannelRailState();
}

class _ChannelRailState extends ConsumerState<ChannelRail> {
  final _place = RailPlace();
  final _channels = StoreStream<List<Channel>>((s) => s.watchRailChannels());
  final _categories = StoreStream<List<ChannelCategoryRow>>(
    (s) => s.watchCategories(),
  );

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final storeAsync = ref.watch(storeProvider);
    final selected = selectedChannelId(context);
    final me = ref.watch(effectiveMeProvider);
    final canManageChannels =
        me != null && me.heldPermissions.hasPermission(Perm.manageChannels);
    final orderState = ref.watch(channelOrderControllerProvider);
    final orderController = ref.read(channelOrderControllerProvider.notifier);

    return Container(
      key: ChannelRail.surfaceKey,
      color: AppBackgroundScope.panelColor(context, tokens.surfaceSunken),
      // One unit to the rest of the shell, so Tab finishes the rail before it leaves.
      child: FocusTraversalGroup(
        child: Column(
          children: [
            // On every platform, title bar included - 0012's 2026-09-25 addendum.
            const RailHeader(),
            Padding(
              padding: const EdgeInsets.fromLTRB(
                AppSpacing.s12,
                AppRhythm.headingTop,
                AppSpacing.s12,
                AppRhythm.headingBottom,
              ),
              // A real field would take focus and a keyboard; this only opens the
              // palette, so AbsorbPointer stops events and the trigger gets them.
              child: LayoutBuilder(
                builder: (context, constraints) => GestureDetector(
                  key: const Key('rail-search-trigger'),
                  onTap: () => openCommandPalette(context),
                  child: AbsorbPointer(
                    child: AppInput(
                      // The whole field is the tap target, so it takes the
                      // design's 44pt size rather than its 32pt one on a phone.
                      size: AppTouchTargets.of(context)
                          ? AppInputSize.lg
                          : AppInputSize.sm,
                      placeholder: 'Search',
                      icon: Icon(
                        AppIcons.search,
                        size: AppSizes.icon16,
                        color: tokens.textSecondary,
                      ),
                      // Keycaps only where a keyboard is and the field has room; at compact width the hint crushed the word Search.
                      trailing:
                          AppTouchTargets.of(context) ||
                              constraints.maxWidth <
                                  MediaQuery.textScalerOf(
                                    context,
                                  ).scale(_searchHintMinWidth)
                          ? null
                          : Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                const AppKbd('Ctrl'),
                                Padding(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 2,
                                  ),
                                  child: Text(
                                    '+',
                                    style: AppText.micro.copyWith(
                                      color: tokens.textSecondary,
                                    ),
                                  ),
                                ),
                                const AppKbd('K'),
                              ],
                            ),
                      semanticLabel: 'Search channels, members and messages',
                    ),
                  ),
                ),
              ),
            ),
            const ForeignAnswerNotice(),
            const OwnerChecklistRow(),
            Expanded(
              child: Stack(
                children: [
                  // Build order is the list's visual order; geometry sent Tab to every header before any channel.
                  Positioned.fill(
                    child: FocusTraversalGroup(
                      policy: WidgetOrderTraversalPolicy(),
                      child: _railBody(
                        storeAsync: storeAsync,
                        orderState: orderState,
                        selected: selected,
                        canManageChannels: canManageChannels,
                        orderController: orderController,
                      ),
                    ),
                  ),
                  // Overlaid on the list, not pushed above it: this answers the drag the reader just made, so it attaches to the list a drag happens in rather than displacing every row above to announce it.
                  if (ref.watch(railMoveFailureProvider) case final failure?)
                    Positioned(
                      left: AppSpacing.s8,
                      right: AppSpacing.s8,
                      bottom: AppSpacing.s8,
                      child: AppErrorState(
                        message: failure,
                        onDismiss: () =>
                            ref.read(railMoveFailureProvider.notifier).state =
                                null,
                      ),
                    )
                  else if (ref.watch(notesOpenFailureProvider)
                      case final failure?)
                    Positioned(
                      left: AppSpacing.s8,
                      right: AppSpacing.s8,
                      bottom: AppSpacing.s8,
                      child: AppErrorState(
                        message: failure,
                        onDismiss: () =>
                            ref.read(notesOpenFailureProvider.notifier).state =
                                null,
                      ),
                    )
                  else if (orderState.error != null)
                    Positioned(
                      left: AppSpacing.s8,
                      right: AppSpacing.s8,
                      bottom: AppSpacing.s8,
                      child: AppErrorState(
                        message: orderState.error!,
                        onRetry: () => unawaited(orderController.retry()),
                        onDismiss: orderController.dismiss,
                      ),
                    )
                  else if (ref.watch(categoryOrderControllerProvider).error
                      case final error?)
                    Positioned(
                      left: AppSpacing.s8,
                      right: AppSpacing.s8,
                      bottom: AppSpacing.s8,
                      child: AppErrorState(
                        message: error,
                        onRetry: () => unawaited(
                          ref
                              .read(categoryOrderControllerProvider.notifier)
                              .retry(),
                        ),
                        onDismiss: ref
                            .read(categoryOrderControllerProvider.notifier)
                            .dismiss,
                      ),
                    ),
                ],
              ),
            ),
            RailUserFooter(activeChannelId: selected),
          ],
        ),
      ),
    );
  }

  Future<void> _signInAgain() async {
    final read = ProviderScope.containerOf(context, listen: false).read;
    final choice = await askSignOut(context, read, keepsUnsent: true);
    if (choice == SignOutChoice.cancel) return;
    final deleteTrial = choice == SignOutChoice.deleteTrial;
    await signOutVia(
      read,
      deleteTrial: deleteTrial,
      end: deleteTrial ? SessionEnd.byUser : SessionEnd.signInAgain,
    );
  }

  Widget _railBody({
    required AsyncValue<MessageStore> storeAsync,
    required ChannelOrderState orderState,
    required String? selected,
    required bool canManageChannels,
    required ChannelOrderController orderController,
  }) {
    return storeAsync.when(
      loading: () => const Center(child: AppSpinner(size: AppSpinnerSize.lg)),
      error: (e, _) => RailFailureNotice(
        failure: localStoreRailFailure(e),
        onRetry: () => ref.invalidate(databaseProvider),
        onSignInAgain: () => unawaited(_signInAgain()),
      ),
      data: (store) => StreamBuilder<List<Channel>>(
        // Deduped to what the rail draws; see MessageStore.watchRailChannels.
        stream: _channels.of(store),
        builder: (context, channelSnapshot) =>
            StreamBuilder<List<ChannelCategoryRow>>(
              stream: _categories.of(store),
              builder: (context, categorySnapshot) {
                final channels = withPendingChannelOrder(
                  channelSnapshot.data ?? const <Channel>[],
                  orderState.pendingOrder,
                );
                // Only once the store has actually answered with nothing; a stream that has not delivered yet is still loading.
                final empty = channelSnapshot.hasData && channels.isEmpty
                    ? _emptyRail()
                    : null;
                if (empty != null) return empty;
                final list = _railList(
                  channels: channels,
                  dmsListed:
                      channelSnapshot.hasData &&
                      ref.watch(initialSyncCompleteProvider),
                  categories: withPendingCategoryOrder(
                    categorySnapshot.data ?? const <ChannelCategoryRow>[],
                    ref.watch(categoryOrderControllerProvider).pendingOrder,
                  ),
                  selected: selected,
                  canManageChannels: canManageChannels,
                  orderController: orderController,
                );
                return Column(
                  children: [
                    RefusedSignInNotice(
                      onSignInAgain: () => unawaited(_signInAgain()),
                    ),
                    Expanded(
                      child: PointerHold(
                        child: canManageChannels ? _backgroundMenu(list) : list,
                      ),
                    ),
                  ],
                );
              },
            ),
      ),
    );
  }

  /// The failure or spinner for a rail the store answered empty, else null.
  Widget? _emptyRail() {
    final failure = emptyRailFailure(ref.watch(syncFailureProvider));
    // The stale failure under a live Retry reads as the tap doing nothing.
    final retrying = ref.watch(syncControllerProvider) == SyncStatus.connecting;
    if (failure == null) return null;
    if (retrying) {
      return const Center(child: AppSpinner(size: AppSpinnerSize.lg));
    }
    return RailFailureNotice(
      failure: failure,
      onRetry: () =>
          unawaited(ref.read(syncControllerProvider.notifier).start()),
      onSignInAgain: () => unawaited(_signInAgain()),
    );
  }

  // Slivers, not one column: the filler sliver gives touch a long-press target under the last row, however short the list is.
  Widget _railList({
    required List<Channel> channels,
    required bool dmsListed,
    required List<ChannelCategoryRow> categories,
    required String? selected,
    required bool canManageChannels,
    required ChannelOrderController orderController,
  }) {
    _place.follow(touch: AppTouchTargets.of(context));
    return CustomScrollView(
      controller: widget.scrollController,
      physics: RailPlacePhysics(
        _place,
        // What a scroll view with no controller of its own takes by default.
        parent: widget.scrollController == null
            ? const AlwaysScrollableScrollPhysics()
            : null,
      ),
      slivers: [
        SliverPadding(
          // The right inset is load-bearing beyond its own look: RailDragHandle's reach cap assumes a row's own edge sits exactly here.
          padding: const EdgeInsets.fromLTRB(
            AppSpacing.s8,
            AppRhythm.headingBottom,
            AppSpacing.s8,
            0,
          ),
          // One box over both sections, on its own layer: the marker slides between sections, and a scroll moves the rows instead of repainting them.
          sliver: SliverToBoxAdapter(
            child: RepaintBoundary(
              child: SelectionMarkerLayer(
                key: widget.markerLayerKey,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    DirectMessagesSection(
                      channels: channels
                          .where((c) => c.kind == dmChannelKind)
                          .toList(),
                      selectedId: selected,
                      listed: dmsListed,
                    ),
                    ChannelCategorySections(
                      channels: channels
                          .where((c) => c.kind != dmChannelKind)
                          .toList(growable: false),
                      categories: categories,
                      selectedId: selected,
                      canManage: canManageChannels,
                      onReorder: (groups) =>
                          unawaited(orderController.reorder(groups)),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
        if (canManageChannels)
          const SliverFillRemaining(
            hasScrollBody: false,
            child: _RailEmptySpace(),
          ),
      ],
    );
  }

  // Wraps the whole viewport so the space under the last row is a target too; a row's own menu sits deeper and wins the arena.
  Widget _backgroundMenu(Widget list) => ContextMenuRegion(
    // False: child is the whole scrollable list, not one row - each row already owns a tab stop, and a second one here rang the whole rail.
    ownsFocusNode: false,
    // Right-click only: a held press here would race the rows; the band under the last row owns the touch long press.
    enableLongPress: false,
    itemsBuilder: railBackgroundMenuItems,
    child: list,
  );
}

/// The "Create channel / Create category" menu of the rail's blank space.
List<Widget> railBackgroundMenuItems(
  BuildContext railContext,
  VoidCallback close,
) {
  final context = menuHostContext(railContext);
  return [
    AppMenuItem(
      label: ActionLabels.createChannel,
      leading: AppIcons.add,
      onTap: () {
        close();
        showCreateChannelSheet(context, initialKind: 'text');
      },
    ),
    AppMenuItem(
      label: ActionLabels.createCategory,
      leading: AppIcons.addCategory,
      onTap: () {
        close();
        showCreateCategorySheet(context);
      },
    ),
  ];
}

/// The band under the last row. Its own region, so a held press here opens the
/// menu without any row's hold-then-move drag in the arena.
class _RailEmptySpace extends StatelessWidget {
  const _RailEmptySpace();

  @override
  Widget build(BuildContext context) => const ContextMenuRegion(
    ownsFocusNode: false,
    itemsBuilder: railBackgroundMenuItems,
    // Opaque: an empty box takes no hit, so the press would fall through to the scroll view.
    child: ColoredBox(
      color: Colors.transparent,
      child: SizedBox(height: AppSpacing.s64, width: double.infinity),
    ),
  );
}
