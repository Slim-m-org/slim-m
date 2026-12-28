// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Routing.
///
/// A shell route wraps the signed-in surfaces so the channel list stays mounted
/// while the conversation changes, rather than the whole tree rebuilding on each
/// navigation. Paths come from [Routes]; no string literals appear at call sites.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:slimm_api/api.dart' show TokenPair;
import 'package:slimm_design_system/design_system.dart'
    show AppSpinner, AppSpinnerSize, HiddenKeyboardObserver;

import '../discord_link_callback.dart';
import '../invite_pending.dart';
import '../link_query.dart';
import '../providers/overlay_cover.dart';
import '../providers/providers.dart';
import '../diagnostics/debug_log.dart';
import '../features/channels/screens/all_messages_screen.dart';
import '../features/channels/providers/threads.dart';
import '../screens/not_found_screen.dart';
import '../features/settings/screens/admin/account_recovery_screen.dart';
import '../features/settings/screens/admin/analytics_screen.dart';
import '../features/settings/screens/admin/bots_screen.dart';

import 'package:slimm_data/data.dart' show Channel;

import '../features/settings/screens/admin/channel_permissions_screen.dart';
import '../features/settings/screens/admin/dock_module_screen.dart';
import '../features/settings/screens/admin/dock_screen.dart';
import '../features/settings/screens/admin/emoji_screen.dart';
import '../features/settings/screens/admin/soundboard_screen.dart';
import '../features/settings/screens/admin/invites_screen.dart';
import '../features/settings/screens/admin/performance_screen.dart';
import '../features/settings/screens/admin/space_voice_screen.dart';
import '../features/settings/screens/admin/reports_screen.dart';
import '../features/settings/screens/admin/last_online_pane.dart';
import '../features/settings/screens/admin/removed_members_screen.dart';
import '../features/settings/screens/admin/role_detail_screen.dart';
import '../features/settings/screens/admin/roles_screen.dart';
import '../features/settings/screens/admin/server_metrics_screen.dart';
import '../features/settings/screens/admin/audit_log_screen.dart';
import '../features/settings/screens/admin/debug_logs_screen.dart';
import '../features/move_server/screens/move_server_screen.dart';
import '../features/settings/screens/admin/export_screen.dart';
import '../features/settings/screens/admin/storage_screen.dart';
import '../features/settings/screens/admin/webhooks_screen.dart';
import '../features/share/providers/incoming_share.dart';
import '../features/share/screens/share_to_screen.dart';
import '../features/messages/screens/unreads_screen.dart';
import '../features/channels/screens/channel_settings_screen.dart';
import '../screens/home_shell.dart';
import '../features/messages/screens/message_deep_link.dart';
import '../features/settings/screens/debug_log_screen.dart';
import '../features/voice/screens/call_stats_screen.dart';
import '../features/auth/screens/onboarding_screen.dart';
import '../features/auth/screens/sign_in_screen.dart';
import '../features/messages/screens/thread_screen.dart';
import '../features/modules/screens/module_panel_screen.dart';
import '../features/modules/screens/web_app_screen.dart';
import 'breakpoints.dart';
import 'screen_step.dart';
import 'chat_arrival_tracker.dart';
import 'cold_modal_launch.dart';
import 'forced_move_tracker.dart';
import 'launch_route.dart';
import 'modal_page.dart';
import 'page_transitions.dart';
import 'routes.dart';
import 'settings_pages.dart';

/// Where Themes and the theme editor lived before they became pages of the
/// Appearance pane; kept out of [Routes] because nothing navigates to them.
const _oldThemesPath = '/settings/themes';
const _oldThemeEditorPath = '/settings/themes/edit';

/// Where Customize lived before it became a pane at every width.
const _oldCustomizePath = '/settings/customize';

/// The app's router.
///
/// Redirection is driven by two facts, not one. The session decides whether the
/// signed-in surfaces are reachable, so a revoked session lands the user on the
/// join flow wherever they were. Which end of that flow they land on is decided
/// by whether a server has ever been chosen: someone who already has one is
/// signed out, not new, and sending them to onboarding asks them to retype an
/// address the app is holding.
final routerProvider = Provider<GoRouter>((ref) {
  // Settings and administration are pushed over the app so they can float as
  // modals with it still visible behind. Without this the address bar would
  // keep saying /channels while a modal is open, so the URL could not be
  // copied, shared or reloaded, and browser back would not close it.
  GoRouter.optionURLReflectsImperativeAPIs = true;
  // Read, not watched: the listenable below already follows every change, and a rebuild would replace the router.
  final session = ref.read(sessionProvider);

  // Read, not watched: the router only builds once startup has restored the remembered server.
  String signedOutHome() => ref.read(chosenServerProvider) == null
      ? Routes.onboarding
      : Routes.signIn;

  var disposed = false;
  ref.onDispose(() => disposed = true);

  final router = GoRouter(
    initialLocation: signedOutHome(),
    observers: [
      OverlayCoverObserver((stack) {
        if (disposed) return;
        ref.read(overlayCoverProvider.notifier).state = stack;
      }),
      HiddenKeyboardObserver(),
    ],
    // Rebuilds the redirect whenever the session changes, which is what makes
    // sign-out and revocation take effect immediately.
    refreshListenable: _RedirectListenable(ref),
    redirect: (context, state) =>
        claimLinkHandBack(ref, state.uri, signedIn: session.isSignedIn) ??
        (session.isSignedIn
            ? claimWebInviteSignedIn(ref, state.uri, showJoin: showJoinFlow)
            : claimWebInvite(ref, state.uri)) ??
        _redirect(
          signedIn: session.isSignedIn,
          location: state.matchedLocation,
          signedOutHome: signedOutHome(),
          sharePending: ref.read(pendingShareProvider) != null,
        ),
    errorBuilder: (context, state) => const NotFoundScreen(),
    routes: [
      // The join flow fades through like the shell's own pages, so signing in hands off into the app as one motion.
      GoRoute(
        path: Routes.onboarding,
        pageBuilder: (context, state) => fadeThroughPage(
          context,
          OnboardingScreen(
            onServerChosen: (server, invite) {
              ref.read(chosenServerProvider.notifier).choose(server);
              ref.read(pendingInviteProvider.notifier).state = invite;
              if (invite == null) {
                ref.read(pendingInviteCommunityProvider.notifier).state = null;
              }
              context.go(Routes.signIn);
            },
          ),
          key: const ValueKey('onboarding'),
        ),
      ),
      GoRoute(
        path: Routes.signIn,
        pageBuilder: (context, state) => fadeThroughPage(
          context,
          const SignInScreen(),
          key: const ValueKey('sign-in'),
        ),
      ),
      GoRoute(
        path: Routes.unreads,
        pageBuilder: (context, state) =>
            modalPage(context, const UnreadsScreen()),
      ),
      GoRoute(
        path: Routes.directMessages,
        pageBuilder: (context, state) =>
            modalPage(context, const AllMessagesScreen()),
      ),
      GoRoute(
        path: Routes.share,
        pageBuilder: (context, state) =>
            modalPage(context, const ShareToScreen()),
      ),
      GoRoute(path: Routes.personalSettings, pageBuilder: personalSettingsPage),
      GoRoute(path: Routes.spaceSettings, pageBuilder: spaceSettingsPage),
      GoRoute(
        path: Routes.adminReports,
        pageBuilder: (context, state) =>
            modalPage(context, const ReportsScreen()),
      ),
      GoRoute(
        path: Routes.adminInvites,
        pageBuilder: (context, state) =>
            modalPage(context, const InvitesScreen()),
      ),
      GoRoute(
        path: Routes.adminRoles,
        pageBuilder: (context, state) =>
            modalPage(context, const RolesScreen()),
      ),
      GoRoute(
        path: '${Routes.adminRoles}/:roleId',
        pageBuilder: (context, state) => modalPage(
          context,
          RoleDetailScreen(roleId: state.pathParameters['roleId']!),
        ),
      ),
      GoRoute(
        path: Routes.adminBots,
        pageBuilder: (context, state) => modalPage(context, const BotsScreen()),
      ),
      GoRoute(
        path: Routes.adminWebhooks,
        pageBuilder: (context, state) =>
            modalPage(context, const WebhooksScreen()),
      ),
      GoRoute(
        path: Routes.adminExport,
        pageBuilder: (context, state) =>
            modalPage(context, const ExportScreen()),
      ),
      GoRoute(
        path: Routes.adminMoveServer,
        pageBuilder: (context, state) =>
            modalPage(context, const MoveServerScreen()),
      ),
      GoRoute(
        path: Routes.adminAccountRecovery,
        pageBuilder: (context, state) =>
            modalPage(context, const AccountRecoveryScreen()),
      ),
      GoRoute(
        path: Routes.adminRemovedMembers,
        pageBuilder: (context, state) =>
            modalPage(context, const RemovedMembersScreen()),
      ),
      GoRoute(
        path: Routes.adminLastOnline,
        pageBuilder: (context, state) =>
            modalPage(context, const LastOnlineScreen()),
      ),
      GoRoute(
        path: Routes.adminOverwrites,
        // `extra` pre-selects a channel when opened from its own menu; absent from Space settings, where the picker leads.
        pageBuilder: (context, state) => modalPage(
          context,
          ChannelPermissionsScreen(initialChannel: state.extra as Channel?),
        ),
      ),
      GoRoute(
        path: Routes.channelSettings,
        // `extra` carries the channel and whether it was open; null on a cold pasted URL.
        pageBuilder: (context, state) => modalPage(
          context,
          ChannelSettingsScreen(args: state.extra as ChannelSettingsRouteArgs?),
        ),
      ),
      GoRoute(
        path: Routes.adminEmoji,
        pageBuilder: (context, state) =>
            modalPage(context, const EmojiScreen()),
      ),
      GoRoute(
        path: Routes.adminSoundboard,
        pageBuilder: (context, state) =>
            modalPage(context, const SoundboardScreen()),
      ),
      GoRoute(
        path: Routes.adminAnalytics,
        pageBuilder: (context, state) =>
            modalPage(context, const AnalyticsScreen()),
      ),
      GoRoute(
        path: Routes.adminPerformance,
        pageBuilder: (context, state) =>
            modalPage(context, const PerformanceScreen()),
      ),
      GoRoute(
        path: Routes.adminSpaceVoice,
        pageBuilder: (context, state) =>
            modalPage(context, const SpaceVoiceScreen()),
      ),
      GoRoute(
        path: Routes.adminStorage,
        pageBuilder: (context, state) =>
            modalPage(context, const StorageScreen()),
      ),
      GoRoute(
        path: Routes.adminAuditLog,
        pageBuilder: (context, state) => modalPage(
          context,
          AuditLogScreen(
            targetId: state.uri.queryParameters[Routes.auditTargetQuery],
          ),
        ),
      ),
      GoRoute(
        path: Routes.adminDebugLogs,
        pageBuilder: (context, state) =>
            modalPage(context, const DebugLogsScreen()),
      ),
      GoRoute(
        path: Routes.adminServerMetrics,
        pageBuilder: (context, state) =>
            modalPage(context, const ServerMetricsScreen()),
      ),
      GoRoute(
        path: Routes.adminDock,
        pageBuilder: (context, state) => modalPage(context, const DockScreen()),
      ),
      GoRoute(
        path: '${Routes.adminDock}/:moduleId',
        pageBuilder: (context, state) => modalPage(
          context,
          DockModuleScreen(
            moduleId: state.pathParameters['moduleId']!,
            source: queryParam(state.uri, 'source'),
          ),
        ),
      ),
      GoRoute(
        path: Routes.callStats,
        pageBuilder: (context, state) =>
            modalPage(context, const CallStatsScreen()),
      ),
      GoRoute(
        path: _oldCustomizePath,
        redirect: (_, _) => Routes.spaceSettingsPane('customize'),
      ),
      GoRoute(
        path: _oldThemesPath,
        redirect: (_, _) => Routes.personalSettingsPage('appearance', 'themes'),
      ),
      GoRoute(
        path: _oldThemeEditorPath,
        redirect: (_, _) =>
            Routes.personalSettingsPage('appearance', 'new-theme'),
      ),
      GoRoute(
        path: Routes.debugLog,
        pageBuilder: (context, state) =>
            modalPage(context, const DebugLogScreen()),
      ),
      GoRoute(
        path: Routes.webAppPattern,
        pageBuilder: (context, state) {
          final channelId = state.pathParameters['channelId']!;
          final moduleId = state.pathParameters['moduleId']!;
          if (channelId.length > 128 || moduleId.length > 128) {
            return _noChannelPage(context);
          }
          // No transition and no modal frame: a native view cannot fade, and the page owns Escape.
          return NoTransitionPage<void>(
            key: state.pageKey,
            child: WebAppScreen(channelId: channelId, moduleId: moduleId),
          );
        },
      ),
      GoRoute(path: Routes.threadPattern, pageBuilder: _threadPage),
      GoRoute(
        path: Routes.modulePanelPattern,
        pageBuilder: (context, state) => modalPage(
          context,
          ModulePanelScreen(
            moduleId: state.pathParameters['moduleId']!,
            command: state.pathParameters['command']!,
          ),
        ),
      ),
      // The shell keeps the channel list alive across conversation changes;
      // the child pages fade through so switching one for another reads as a
      // navigation rather than an instant swap.
      ShellRoute(
        observers: [HiddenKeyboardObserver()],
        builder: (context, state, child) => HomeShell(child: child),
        routes: [
          GoRoute(
            path: Routes.channels,
            pageBuilder: (context, state) => fadeThroughPage(
              context,
              const NoChannelPage(),
              key: const ValueKey('no-channel'),
            ),
            routes: [
              GoRoute(path: ':channelId', pageBuilder: _channelPage),
              GoRoute(path: Routes.messagePattern, pageBuilder: _messagePage),
            ],
          ),
        ],
      ),
    ],
  );
  putShellUnderColdModal(
    router,
    launch: WidgetsBinding.instance.platformDispatcher.defaultRouteName,
  );
  final launch = ref.read(launchRouteProvider);
  router.routerDelegate.addListener(
    () => launch.showed(router.routerDelegate.currentConfiguration.uri.path),
  );
  final stopChatArrivals = trackChatArrivals(router, ref.container);
  ref.onDispose(stopChatArrivals);
  ref.onDispose(trackForcedMoves(router, ref.container));
  // A turn later: the delegate also notifies during a build, where no provider may change.
  router.routerDelegate.addListener(
    () => scheduleMicrotask(() {
      if (disposed) return;
      ref.read(debugLogProvider.notifier).step(screenStep(router));
    }),
  );
  return router;
});

/// Hands the join flow to the account that now holds a tapped invite.
void showJoinFlow(ProviderContainer container) =>
    container.read(routerProvider).go(Routes.onboarding);

String? _redirect({
  required bool signedIn,
  required String location,
  required String signedOutHome,
  required bool sharePending,
}) {
  final onJoinFlow = location == Routes.signIn || location == Routes.onboarding;
  // Anywhere in the join flow is left alone, so a signed-out user can walk
  // back to onboarding to pick a different server or redeem an invite.
  if (!signedIn) return onJoinFlow ? null : signedOutHome;
  // A share from the OS sheet outranks wherever the person was, and signing in resumes it.
  if (sharePending) return location == Routes.share ? null : Routes.share;
  if (location == Routes.share) return Routes.channels;
  if (onJoinFlow) return Routes.channels;
  return null;
}

/// A thread as a page of its own, with the theme's picture behind it as in the
/// chat it came from.
Page<void> threadModalPage(BuildContext context, String threadId) =>
    modalPage(context, ThreadScreen(channelId: threadId), showsPicture: true);

Page<void> _threadPage(BuildContext context, GoRouterState state) {
  final threadId = state.pathParameters['channelId']!;
  final width = MediaQuery.sizeOf(context).width;
  // A cold-opened thread - deep link, reload, notification - docks beside its parent at widths that fit the pane, the same as an in-app open (UX1); below that it stays the modal.
  if (LayoutClass.fromWidth(width).fitsThreadPane(width)) {
    return NoTransitionPage<void>(
      child: _ThreadDockRedirect(threadId: threadId),
    );
  }
  return threadModalPage(context, threadId);
}

Page<void> _noChannelPage(BuildContext context) => fadeThroughPage(
  context,
  const NoChannelSelected(),
  key: const ValueKey('no-channel'),
);

Page<void> _channelPage(BuildContext context, GoRouterState state) {
  final channelId = state.pathParameters['channelId']!;
  // Generously over a uuid's 36; see client_transport.dart.
  if (channelId.length > 128) return _noChannelPage(context);
  return fadeThroughPage(
    context,
    ConversationPane(
      channelId: channelId,
      openChat: Routes.opensChat(state.uri),
      openDetails: Routes.opensDetails(state.uri),
    ),
    key: ValueKey('channel-$channelId'),
  );
}

Page<void> _messagePage(BuildContext context, GoRouterState state) {
  final channelId = state.pathParameters['channelId']!;
  final messageId = state.pathParameters['messageId']!;
  // Same bound as the channel route above.
  if (channelId.length > 128 || messageId.length > 128) {
    return _noChannelPage(context);
  }
  // One page key per channel, so moving between a channel and its links swaps the child, not the page.
  return fadeThroughPage(
    context,
    MessageDeepLink(channelId: channelId, messageId: messageId),
    key: ValueKey('channel-$channelId'),
  );
}

/// Bridges what the redirect depends on to a Listenable, which is what
/// GoRouter's refresh hook takes: the session, and a share arriving.
///
/// A share being cleared does not refresh: the caller navigates on right
/// after, and a refresh in between would race that navigation.
class _RedirectListenable extends ChangeNotifier {
  _RedirectListenable(Ref ref) {
    _subscription = ref.read(sessionProvider).changes.listen((_) {
      notifyListeners();
    });
    ref.onDispose(() => _subscription.cancel());
    ref.listen<PendingShare?>(pendingShareProvider, (_, next) {
      if (next != null) notifyListeners();
    });
  }

  late final StreamSubscription<TokenPair?> _subscription;
}

/// The wide-width landing for a cold-opened `/thread/:id`: resolve its parent
/// channel, then hand off to the shell with the thread docked rather than
/// showing the modal (UX1). A spinner covers the one-frame resolve; if the
/// parent cannot be resolved (offline, or a thread whose parent is gone) it
/// falls back to the thread on its own, exactly what the modal route showed.
class _ThreadDockRedirect extends ConsumerWidget {
  const _ThreadDockRedirect({required this.threadId});

  final String threadId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return ref
        .watch(threadParentProvider(threadId))
        .when(
          loading: () => const _RedirectSpinner(),
          error: (_, _) => ThreadScreen(channelId: threadId),
          data: (parent) {
            final parentChannelId = parent.parentChannelId;
            if (parentChannelId == null) {
              return ThreadScreen(channelId: threadId);
            }
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (!context.mounted) return;
              final container = ProviderScope.containerOf(
                context,
                listen: false,
              );
              // Replaces the thread's entry, or browser back lands on it and this redirect pushes forward again.
              Router.neglect(
                context,
                () => context.go(Routes.channel(parentChannelId)),
              );
              // Docked a frame after landing: mounted mid-navigation, the web composer focused an input the outgoing page owned and dropped every keystroke.
              WidgetsBinding.instance.addPostFrameCallback(
                (_) => dockThread(
                  container,
                  threadId,
                  besideChannelId: parentChannelId,
                  fromPage: true,
                ),
              );
            });
            return const _RedirectSpinner();
          },
        );
  }
}

class _RedirectSpinner extends StatelessWidget {
  const _RedirectSpinner();

  @override
  Widget build(BuildContext context) => const Scaffold(
    body: Center(child: AppSpinner(size: AppSpinnerSize.lg)),
  );
}
