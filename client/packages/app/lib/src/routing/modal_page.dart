// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// How a settings or administration screen is presented.
///
/// On a phone it is the whole window, because a phone has room for one thing
/// at a time and taking it over is the point. On a desktop window it floats
/// over the app instead: the rail and the conversation stay where they were,
/// the panel is only as big as it needs to be, and clicking beside it or
/// pressing Escape puts it away. A screen that swallows a monitor to show
/// eight rows is the phone layout wearing a desktop's clothes.
library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:slimm_design_system/design_system.dart';

import '../features/background/widgets/app_background_host.dart';
import '../features/settings/providers/theme_trial.dart';
import '../features/settings/widgets/theme_trial_host.dart';
import '../features/voice/widgets/strip_edge.dart';
import '../features/voice/widgets/voice_strip_indicator.dart';
import '../widgets/rise_fade_transition.dart';

/// How large the floating panel is allowed to get.
///
/// Tall rather than square: these are lists, and a short wide panel wastes the
/// height a monitor has most of.
const double kModalMaxWidth = 860;
const double kModalMaxHeight = 720;

/// Space settings' own panel, bigger than the shared one: its panes are the
/// busiest in the app (roles, permissions, emoji), see decision 0061.
const double kSpaceSettingsModalMaxWidth = 1100;
const double kSpaceSettingsModalMaxHeight = 800;

/// The dim behind anything modal. One value, so a palette and a settings
/// panel do not darken the app by different amounts.
const Color kScrimColor = Color(0x99000000);

/// The page for a route that is a screen on a phone and a modal on a desktop.
///
/// [child] is the screen itself, unchanged: it keeps its own app bar, which
/// becomes the panel's title bar, so neither the screen nor its tests need to
/// know which of the two it is being shown as.
///
/// One page type at every width: a different page per layout made the
/// navigator replace the route when a window crossed [kCompactWidth], which
/// threw away whatever the screen and any sheet over it were holding.
/// [_ModalSurface] re-lays the same [child] out instead, and the transition
/// follows the width the same way.
///
/// With [showsPicture] the whole-window form has the picture of the theme in
/// use behind it, as a conversation has, and [child] leaves its surfaces clear.
Page<void> modalPage(
  BuildContext context,
  Widget child, {
  double maxWidth = kModalMaxWidth,
  double maxHeight = kModalMaxHeight,
  bool showsPicture = false,
}) {
  // The motion spec's one 280ms moment: scrim and panel enter together, the
  // panel rising 16px; the exit runs faster (180ms, ease-in) because leaving
  // should always feel quicker than arriving.
  return _ModalPage(
    barrierLabel: 'Dismiss',
    transitionDuration: AppMotion.reduced(context, AppMotion.slow),
    reverseTransitionDuration: AppMotion.reduced(context, AppMotion.base),
    transitionsBuilder: (context, animation, secondary, child) {
      if (MediaQuery.sizeOf(context).width < kCompactWidth) {
        return Theme.of(context).pageTransitionsTheme.buildTransitions<void>(
          ModalRoute.of(context)! as PageRoute<void>,
          context,
          animation,
          secondary,
          child,
        );
      }
      return RiseFadeTransition(animation: animation, rise: 16, child: child);
    },
    child: _AsideForThemeTrial(
      child: _ModalSurface(
        maxWidth: maxWidth,
        maxHeight: maxHeight,
        showsPicture: showsPicture,
        child: _EscapeDismisses(child: AppBoundedWidth(child: child)),
      ),
    ),
  );
}

/// A [CustomTransitionPage] whose dim steps aside while a theme is tried on the
/// app under it.
class _ModalPage extends CustomTransitionPage<void> {
  const _ModalPage({
    required super.child,
    required super.transitionsBuilder,
    super.transitionDuration,
    super.reverseTransitionDuration,
    super.barrierLabel,
  }) : super(
         opaque: false,
         barrierDismissible: true,
         barrierColor: kScrimColor,
       );

  @override
  Route<void> createRoute(BuildContext context) => _ModalRoute(this);
}

class _ModalRoute extends PageRoute<void> {
  _ModalRoute(_ModalPage page) : super(settings: page);

  _ModalPage get _page => settings as _ModalPage;

  @override
  bool get opaque => _page.opaque;

  @override
  bool get barrierDismissible => _page.barrierDismissible;

  @override
  Color? get barrierColor => _page.barrierColor;

  @override
  String? get barrierLabel => _page.barrierLabel;

  @override
  bool get maintainState => _page.maintainState;

  @override
  Duration get transitionDuration => _page.transitionDuration;

  @override
  Duration get reverseTransitionDuration => _page.reverseTransitionDuration;

  @override
  Widget buildModalBarrier() => Consumer(
    builder: (_, ref, _) =>
        ref.watch(themeTrialProvider.select((t) => t != null))
        ? const ThemeTrialShield()
        : super.buildModalBarrier(),
  );

  @override
  Widget buildPage(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
  ) => Semantics(
    scopesRoute: true,
    explicitChildNodes: true,
    child: _page.child,
  );

  @override
  Widget buildTransitions(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) => _page.transitionsBuilder(context, animation, secondaryAnimation, child);
}

/// Out of sight, focus and reach while a theme is tried, and otherwise as it
/// was left.
class _AsideForThemeTrial extends ConsumerWidget {
  const _AsideForThemeTrial({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final trying = ref.watch(themeTrialProvider.select((t) => t != null));
    return TickerMode(
      enabled: !trying,
      child: ExcludeFocus(
        excluding: trying,
        child: Offstage(offstage: trying, child: child),
      ),
    );
  }
}

/// Pops the route on Escape from anywhere inside it.
///
/// The framework's own Escape handling resolves `DismissIntent` from the
/// focused widget, and the nearest handler wins even when it is disabled. Any
/// [Scaffold] in the screen installs a drawer handler that is disabled unless a
/// drawer is open, so once a control below it held focus the route's handler
/// was never reached and Escape did nothing.
class _EscapeDismisses extends StatelessWidget {
  const _EscapeDismisses({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Focus(
      canRequestFocus: false,
      skipTraversal: true,
      onKeyEvent: (node, event) {
        if (event is! KeyDownEvent ||
            event.logicalKey != LogicalKeyboardKey.escape ||
            !(ModalRoute.of(context)?.barrierDismissible ?? false)) {
          return KeyEventResult.ignored;
        }
        Navigator.of(context).maybePop();
        return KeyEventResult.handled;
      },
      child: child,
    );
  }
}

/// The whole window on a phone, the floating panel on a desktop, around one
/// [child] whose state moves with it when the window crosses the width.
class _ModalSurface extends ConsumerStatefulWidget {
  const _ModalSurface({
    required this.child,
    required this.maxWidth,
    required this.maxHeight,
    required this.showsPicture,
  });

  final Widget child;
  final double maxWidth;
  final double maxHeight;
  final bool showsPicture;

  @override
  ConsumerState<_ModalSurface> createState() => _ModalSurfaceState();
}

class _ModalSurfaceState extends ConsumerState<_ModalSurface> {
  final _contentKey = GlobalKey();

  @override
  Widget build(BuildContext context) {
    final content = KeyedSubtree(key: _contentKey, child: widget.child);
    if (MediaQuery.sizeOf(context).width >= kCompactWidth) {
      return _ModalPanel(
        maxWidth: widget.maxWidth,
        maxHeight: widget.maxHeight,
        child: content,
      );
    }
    final tokens = Theme.of(context).extension<AppTokens>()!;
    // Above the content while typing, so a focused field keeps the keyboard's edge, the same as the shell.
    final keyboardUp = MediaQuery.viewInsetsOf(context).bottom > 0;
    final page = keyboardUp
        ? _TopStripLayout(content: content)
        : Column(
            children: [
              // The strip below holds the bottom inset, so the content must not add it a second time.
              Expanded(
                child: MediaQuery.removePadding(
                  context: context,
                  removeBottom: true,
                  child: content,
                ),
              ),
              const SafeArea(
                top: false,
                bottom: false,
                child: VoiceStripIndicator(),
              ),
              StripEdge(
                tucked: true,
                stands: ref.watch(callStripShowsProvider),
              ),
            ],
          );
    // The opaque page fills the window, so the barrier and the page behind it must not be read out.
    return BlockSemantics(
      // A Material, not a bare colour: text placed here with no Material above it drew Flutter's yellow underline.
      child: Material(
        color: tokens.surfaceBase,
        child: widget.showsPicture
            ? AppBackgroundHost(
                child: PaneSurface(color: tokens.surfaceBase, child: page),
              )
            : page,
      ),
    );
  }
}

/// The call strip above [content] while the keyboard is up. Only a visible strip takes the status bar inset; otherwise the content's own header does.
class _TopStripLayout extends ConsumerWidget {
  const _TopStripLayout({required this.content});

  final Widget content;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final stripShows = ref.watch(callStripShowsProvider);
    return Column(
      children: [
        if (stripShows)
          const SafeArea(
            bottom: false,
            child: VoiceStripIndicator(atTop: true),
          ),
        Expanded(
          child: stripShows
              ? MediaQuery.removePadding(
                  context: context,
                  removeTop: true,
                  child: content,
                )
              : content,
        ),
      ],
    );
  }
}

class _ModalPanel extends StatelessWidget {
  const _ModalPanel({
    required this.child,
    required this.maxWidth,
    required this.maxHeight,
  });

  final Widget child;
  final double maxWidth;
  final double maxHeight;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    // Nothing underneath means this was opened cold, from a pasted URL rather
    // than from inside the app, and a transparent route would show the void
    // behind it. The app's own background stands in for the shell that would
    // otherwise be there.
    final floating = Navigator.of(context).canPop();
    final size = MediaQuery.sizeOf(context);

    // Floating over the dimmed app, the barrier already separates the panel
    // and a shadow completes it. Opened cold there is no barrier and the
    // ground is the panel's own colour, where a hairline border disappears
    // in light theme and the content read as loose text on a blank window;
    // a sunken backdrop separates the two by contrast instead.
    final panel = Center(
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxWidth: maxWidth,
          maxHeight: size.height * 0.86 < maxHeight
              ? size.height * 0.86
              : maxHeight,
        ),
        child: DecoratedBox(
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(AppRadii.card),
            boxShadow: floating ? AppShadows.float : null,
          ),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(AppRadii.card),
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: tokens.surfaceBase,
                border: Border.all(color: tokens.borderSubtle),
                borderRadius: BorderRadius.circular(AppRadii.card),
              ),
              child: child,
            ),
          ),
        ),
      ),
    );

    if (floating) return panel;
    return ColoredBox(color: tokens.surfaceSunken, child: panel);
  }
}
