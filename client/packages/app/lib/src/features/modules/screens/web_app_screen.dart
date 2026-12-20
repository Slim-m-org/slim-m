// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The /play route of a module's web app (decision 0149): entering it starts
/// that game full size, or brings the running one back. The page itself is
/// drawn by `GameWindowLayer` above the router, so it survives this route.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../../providers/overlay_cover.dart';
import '../../../routing/routes.dart';
import '../../../widgets/confirm_dialog.dart';
import '../providers/running_game.dart';
import '../providers/web_apps.dart';

class WebAppScreen extends ConsumerStatefulWidget {
  const WebAppScreen({
    super.key,
    required this.channelId,
    required this.moduleId,
  });

  final String channelId;
  final String moduleId;

  @override
  ConsumerState<WebAppScreen> createState() => _WebAppScreenState();
}

class _WebAppScreenState extends ConsumerState<WebAppScreen> {
  late final RunningGameController _controller;
  late final ProviderContainer _account;
  bool _entered = false;
  bool _closeWhenReached = false;

  @override
  void initState() {
    super.initState();
    _account = ProviderScope.containerOf(context, listen: false);
    _controller = ref.read(runningGameProvider.notifier);
    // A provider may not change while the tree builds.
    scheduleMicrotask(() {
      if (mounted) unawaited(_enter());
    });
  }

  @override
  void dispose() {
    final controller = _controller;
    final (channelId, moduleId) = (widget.channelId, widget.moduleId);
    // Leaving the route any way at all keeps the game, as a small window.
    scheduleMicrotask(() {
      if (!controller.alive) return;
      final running = _account.read(runningGameProvider);
      if (running != null &&
          running.isGame(channelId, moduleId) &&
          running.size == GameSize.full) {
        // A page that never started has nothing to keep, as the header's Back already decides.
        controller.live ? controller.minimise() : controller.leave();
      }
    });
    super.dispose();
  }

  String _nameOf(String channelId, String moduleId) {
    final apps = _account.read(webAppsProvider(channelId)).valueOrNull;
    final app = apps == null ? null : webAppOf(apps, moduleId);
    return app?.title ?? 'this game';
  }

  Future<void> _enter() async {
    // The overlays already up lie under this page, and must not hide the game over it.
    _account.read(gameOverlaysBelowProvider.notifier).state = _account
        .read(overlayCoverProvider)
        .routes;
    final running = _account.read(runningGameProvider);
    if (running != null && !running.isGame(widget.channelId, widget.moduleId)) {
      final leave = await confirmDangerousAction(
        context,
        title: 'Leave ${_nameOf(running.channelId, running.moduleId)}?',
        message:
            'Starting ${_nameOf(widget.channelId, widget.moduleId)} closes it.',
        confirmLabel: 'Leave game',
        cancelLabel: 'Keep playing',
      );
      if (!mounted) return;
      if (!leave) return _close();
    }
    _controller.enter(widget.channelId, widget.moduleId);
    setState(() => _entered = true);
  }

  /// Ends this page's own route, even when something was opened over it since.
  void _close() {
    if (!mounted) return;
    final route = ModalRoute.of(context);
    if (route != null && !route.isCurrent) {
      // Not removed from under what was opened over it: the router would still list it, and a refresh would open it again.
      setState(() => _closeWhenReached = true);
    } else if (context.canPop()) {
      context.pop();
    } else {
      context.go(Routes.channels);
    }
  }

  @override
  Widget build(BuildContext context) {
    // Back to chat and Leave game both end this page's turn at full size.
    ref.listen(runningGameProvider, (_, next) {
      final here =
          next != null &&
          next.isGame(widget.channelId, widget.moduleId) &&
          next.size == GameSize.full;
      if (_entered && !here) {
        _entered = false;
        _close();
      }
    });
    if (!identical(ProviderScope.containerOf(context), _account)) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _close());
    }
    final route = ModalRoute.of(context);
    if (_closeWhenReached && (route?.isCurrent ?? false)) {
      _closeWhenReached = false;
      WidgetsBinding.instance.addPostFrameCallback((_) => _close());
    }
    final below = ref.watch(gameOverlaysBelowProvider);
    final covered = ref.watch(
      overlayCoverProvider.select((stack) => stack.hasAbove(below)),
    );
    // A page opened over this one, and not a sheet, leaves the game small.
    if (_entered && route != null && !route.isCurrent && !covered) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _controller.alive) _controller.minimise();
      });
    }
    final tokens = Theme.of(context).extension<AppTokens>()!;
    return Scaffold(backgroundColor: tokens.surfaceBase);
  }
}
