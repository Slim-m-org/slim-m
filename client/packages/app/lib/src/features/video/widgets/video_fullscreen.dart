// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A phone player's own fullscreen: the page asked for it, so its view moves
/// to a route of its own, the one time a portrait-locked phone may turn (0058).
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../../providers/phone_landscape.dart';
import '../../../widgets/system_bars.dart';
import '../../../widgets/covers_page.dart';
import '../../voice/widgets/call_arrivals_notice.dart';

const Duration _routeFade = Duration(milliseconds: 300);

/// Shows and takes down one player's fullscreen route.
class VideoFullscreenRoute {
  PageRoute<void>? _route;
  bool _on = false;

  /// [page] wraps [view] in a page of its own where the player's default will not do; [instant] skips the route's animation.
  void show(
    BuildContext context,
    Widget view,
    void Function() onExit, {
    Widget Function(Widget view)? page,
    bool instant = false,
  }) {
    if (_on) return;
    _on = true;
    final route = _route = PageRouteBuilder<void>(
      opaque: true,
      transitionDuration: instant ? Duration.zero : _routeFade,
      reverseTransitionDuration: instant ? Duration.zero : _routeFade,
      pageBuilder: (_, _, _) =>
          page?.call(view) ?? _VideoFullscreen(view: view),
    );
    unawaited(
      Navigator.of(context, rootNavigator: true).push(route).then((_) {
        if (_on) {
          _on = false;
          onExit();
        }
      }),
    );
  }

  void hide() {
    if (!_on) return;
    _on = false;
    _takeDown(_route);
  }

  /// For the owner's dispose, while the tree is locked.
  void dispose() {
    if (!_on) return;
    _on = false;
    final route = _route;
    // The tree is locked while the owner disposes, so the route leaves after the frame.
    SchedulerBinding.instance.addPostFrameCallback((_) => _takeDown(route));
  }

  /// Takes down [route] itself, whatever lies above it by now.
  static void _takeDown(PageRoute<void>? route) {
    final navigator = route?.navigator;
    if (route == null || navigator == null || !route.isActive) return;
    if (route.isCurrent) {
      navigator.pop();
    } else {
      navigator.removeRoute(route);
    }
  }
}

/// The player's own fullscreen view, which a phone may turn landscape for.
class _VideoFullscreen extends ConsumerStatefulWidget {
  const _VideoFullscreen({required this.view});

  final Widget view;

  @override
  ConsumerState<_VideoFullscreen> createState() => _VideoFullscreenState();
}

class _VideoFullscreenState extends ConsumerState<_VideoFullscreen> {
  late final PhoneLandscapeHold _landscape;

  @override
  void initState() {
    super.initState();
    _landscape = PhoneLandscapeHold(
      ref.read(orientationChannelProvider),
      ref.read(portraitLockedPhoneProvider.notifier),
    );
    unawaited(_landscape.enter());
    unawaited(
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky),
    );
  }

  @override
  void dispose() {
    _landscape.release();
    unawaited(drawUnderSystemBars());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ColoredBox(
    color: const Color(0xFF000000),
    child: CallArrivalsOverlay(
      top: AppSpacing.s12,
      child: CoversPage(child: widget.view),
    ),
  );
}
