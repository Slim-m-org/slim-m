// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Trying a theme on the whole app: the app gets shorter to make room for a
/// bar under it, and stays scrollable but not pressable until a choice is made.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../voice/providers/voice_flags.dart';
import '../providers/theme_gallery_actions.dart';
import '../providers/theme_trial.dart';

/// Ends a running trial with the old theme back; false when none is running.
bool cancelThemeTrial(BuildContext context) =>
    ProviderScope.containerOf(
      context,
      listen: false,
    ).read(themeTrialProvider.notifier).end() !=
    null;

/// Lays [child], the app, out above the bar. The tree around it is the same
/// with and without a trial, so nothing in the app is built anew.
class ThemeTrialHost extends ConsumerWidget {
  const ThemeTrialHost({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final trying = ref.watch(themeTrialProvider.select((t) => t != null));
    // An answered call belongs to the app, not to a theme somebody is trying.
    ref.listen(voiceFlagsProvider.select((v) => v.callLive), (_, live) {
      if (live) ref.read(themeTrialProvider.notifier).end();
    });
    return Column(
      children: [
        Expanded(
          child: MediaQuery.removePadding(
            context: context,
            removeBottom: trying,
            child: child,
          ),
        ),
        if (trying) const ThemeTrialBar(),
      ],
    );
  }
}

/// Over the app during a trial: takes every press, and lets it scroll.
class ThemeTrialShield extends StatefulWidget {
  const ThemeTrialShield({super.key});

  @override
  State<ThemeTrialShield> createState() => _ThemeTrialShieldState();
}

class _ThemeTrialShieldState extends State<ThemeTrialShield> {
  /// How far from the left edge a swipe back starts, and how far it goes.
  static const _edge = 24.0;
  static const _far = 48.0;

  double? _from;
  double _moved = 0;

  /// From where the finger lands: a drag only starts once it has moved.
  void _down(DragDownDetails details) {
    _from = details.localPosition.dx;
    _moved = 0;
  }

  void _end(DragEndDetails _) {
    if ((_from ?? _edge) < _edge && _moved > _far) cancelThemeTrial(context);
  }

  @override
  Widget build(BuildContext context) => BlockSemantics(
    child: GestureDetector(
      key: const Key('theme-trial-shield'),
      behavior: HitTestBehavior.translucent,
      excludeFromSemantics: true,
      onTap: () {},
      onDoubleTap: () {},
      onSecondaryTap: () {},
      onLongPress: () {},
      onHorizontalDragDown: _down,
      onHorizontalDragUpdate: (d) => _moved += d.primaryDelta ?? 0,
      onHorizontalDragEnd: _end,
      child: const SizedBox.expand(),
    ),
  );
}

const _barWidth = 520.0;

class ThemeTrialBar extends ConsumerStatefulWidget {
  const ThemeTrialBar({super.key});

  @override
  ConsumerState<ThemeTrialBar> createState() => _ThemeTrialBarState();
}

class _ThemeTrialBarState extends ConsumerState<ThemeTrialBar> {
  final _use = FocusNode(debugLabel: 'use theme');
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _use.requestFocus();
    });
  }

  @override
  void dispose() {
    _use.dispose();
    super.dispose();
  }

  void _step(int by) {
    if (!_busy) ref.read(themeTrialProvider.notifier).step(by);
  }

  void _cancel() {
    if (!_busy) ref.read(themeTrialProvider.notifier).end();
  }

  Future<void> _keep() async {
    if (_busy) return;
    setState(() => _busy = true);
    final container = ProviderScope.containerOf(context, listen: false);
    final device = MediaQuery.platformBrightnessOf(context);
    final tried = container.read(themeTrialProvider)!.current;
    await ThemeGalleryActions(container).use(tried, device);
    container.read(themeTrialProvider.notifier).end();
  }

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final name = ref.watch(themeTrialProvider.select((t) => t?.current.name));
    final compact = MediaQuery.sizeOf(context).width < kCompactWidth;
    final step = _stepper(tokens, name ?? '');
    final cancel = AppButton(
      key: const Key('theme-trial-cancel'),
      label: 'Cancel',
      full: compact,
      touch: compact ? true : null,
      onPressed: _cancel,
    );
    final use = AppButton(
      key: const Key('theme-trial-use'),
      label: 'Use theme',
      variant: AppButtonVariant.primary,
      full: compact,
      touch: compact ? true : null,
      focusNode: _use,
      onPressed: () => unawaited(_keep()),
    );
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.escape): _cancel,
        const SingleActivator(LogicalKeyboardKey.arrowLeft): () => _step(-1),
        const SingleActivator(LogicalKeyboardKey.arrowRight): () => _step(1),
      },
      child: FocusScope(
        child: DecoratedBox(
          key: const Key('theme-trial-bar'),
          decoration: BoxDecoration(
            color: tokens.surfaceRaised,
            border: Border(top: BorderSide(color: tokens.borderSubtle)),
          ),
          child: Material(
            type: MaterialType.transparency,
            child: SafeArea(
              top: false,
              child: Center(
                heightFactor: 1,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: _barWidth),
                  child: Padding(
                    padding: const EdgeInsets.all(AppSpacing.s12),
                    child: compact
                        ? Column(
                            mainAxisSize: MainAxisSize.min,
                            spacing: AppSpacing.s8,
                            children: [
                              step,
                              Row(
                                spacing: AppSpacing.s8,
                                children: [
                                  Expanded(child: cancel),
                                  Expanded(child: use),
                                ],
                              ),
                            ],
                          )
                        : Row(
                            spacing: AppSpacing.s8,
                            children: [
                              Expanded(child: step),
                              cancel,
                              use,
                            ],
                          ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// No tooltips on the arrows: the bar sits outside the overlay they need.
  Widget _stepper(AppTokens tokens, String name) => Row(
    children: [
      AppIconButton(
        key: const Key('theme-trial-previous'),
        icon: AppIcons.chevronLeft,
        semanticLabel: 'Previous theme',
        onPressed: () => _step(-1),
      ),
      Expanded(
        child: Semantics(
          liveRegion: true,
          container: true,
          label: '$name, preview',
          excludeSemantics: true,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: AppText.ui.copyWith(
                  color: tokens.textPrimary,
                  fontWeight: AppWeights.semi,
                ),
              ),
              Text(
                'Preview',
                style: AppText.caption.copyWith(color: tokens.textSecondary),
              ),
            ],
          ),
        ),
      ),
      AppIconButton(
        key: const Key('theme-trial-next'),
        icon: AppIcons.chevronRight,
        semanticLabel: 'Next theme',
        onPressed: () => _step(1),
      ),
    ],
  );
}
