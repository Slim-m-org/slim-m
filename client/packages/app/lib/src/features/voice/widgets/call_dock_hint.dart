// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A short bubble over a dock control, shown once: which microphone a call
/// opened, and that the share button holds options on a phone.
///
/// The bubble floats in the overlay and ignores pointers, so it never changes
/// the dock's size, what its hairlines measure, or who gets a tap. It names what it is
/// about in words, so it carries no information a tooltip would have held
/// (docs/design/desktop-vs-mobile.md, never a tooltip on touch).
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../../providers/providers.dart';
import '../../../widgets/dock_height_reporter.dart';
import '../../../widgets/floating_dock_card.dart';
import '../providers/call_dock_hint.dart';

/// How long a hint stays before it is remembered as seen.
const dockHintDuration = Duration(seconds: 8);

class DockHintAnchor extends ConsumerStatefulWidget {
  const DockHintAnchor({
    super.key,
    required this.target,
    required this.child,
    this.enabled = true,
  });

  final DockHintTarget target;
  final Widget child;

  /// The bubble's box, for tests that measure where it sits.
  static const bubbleKey = Key('dock-hint-bubble');

  /// False while the control it points at cannot be used, so it is never pointed at.
  final bool enabled;

  @override
  ConsumerState<DockHintAnchor> createState() => _DockHintAnchorState();
}

class _DockHintAnchorState extends ConsumerState<DockHintAnchor> {
  final _link = LayerLink();
  final _portal = OverlayPortalController();
  Timer? _timer;
  DockHint? _hint;
  DockHint? _shown;

  /// Measured after a frame: during a build the render objects above may not be laid out yet.
  double _liftBy = 0;
  bool _touch = false;
  bool _started = false;
  int _generation = 0;
  StateController<Map<Object, double>>? _room;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final touch = AppTouchTargets.of(context);
    if (_started && touch == _touch) return;
    _started = true;
    _touch = touch;
    unawaited(_resolve());
  }

  @override
  void dispose() {
    _timer?.cancel();
    final room = _room;
    if (room != null) {
      // A provider write is not allowed while the tree is being torn down.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (room.mounted) _write(room, this, 0);
      });
    }
    super.dispose();
  }

  Future<void> _resolve() async {
    final container = ProviderScope.containerOf(context, listen: false);
    final generation = ++_generation;
    final hint = await resolveDockHint(container, touch: _touch);
    if (mounted && generation == _generation) setState(() => _hint = hint);
  }

  void _sync(DockHint? wanted) {
    if (wanted?.seenKey == _shown?.seenKey &&
        wanted?.seenValue == _shown?.seenValue) {
      return;
    }
    _timer?.cancel();
    _shown = wanted;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (_shown == null) {
        _claim(0);
        if (_portal.isShowing) _portal.hide();
        return;
      }
      _measureLift();
      if (!_portal.isShowing) _portal.show();
    });
    if (wanted != null) {
      _timer = Timer(dockHintDuration, () => unawaited(_dismiss(wanted)));
    }
  }

  void _claim(double height) {
    if (!mounted) return;
    _room ??= ref.read(dockHintRoomProvider.notifier);
    _write(_room!, this, height);
  }

  static void _write(
    StateController<Map<Object, double>> room,
    Object anchor,
    double height,
  ) {
    if ((room.state[anchor] ?? 0) == height) return;
    room.state = {
      for (final held in room.state.entries)
        if (held.key != anchor) held.key: held.value,
      if (height > 0) anchor: height,
    };
  }

  Future<void> _dismiss(DockHint hint) async {
    final prefs = await ref.read(preferencesProvider.future);
    await hint.remember(prefs);
    if (!mounted) return;
    ref.read(dockHintEpochProvider.notifier).state++;
  }

  /// How far the dock card's top edge sits above this control: the rows above
  /// it (a bot's controls, a folded canvas toggle) that the bubble must clear.
  double _lift() {
    final control = context.findRenderObject();
    if (control is! RenderBox || !control.hasSize) return 0;
    final cardTop = FloatingDockCard.topEdgeOf(context, null);
    if (cardTop == null) return 0;
    return control.localToGlobal(Offset.zero).dy - cardTop;
  }

  void _measureLift() {
    final lift = _lift();
    if (lift != _liftBy) setState(() => _liftBy = lift);
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(dockHintEpochProvider, (_, _) => unawaited(_resolve()));
    // A call covered by its chat points at nothing, and its hint waits to be seen.
    final shown = widget.enabled && TickerMode.valuesOf(context).enabled;
    final hint = shown ? _hint : null;
    _sync(hint?.target == widget.target ? hint : null);
    final left = widget.target == DockHintTarget.mic;
    return AppOverlayPortal(
      controller: _portal,
      overlayChildBuilder: (context) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _measureLift();
        });
        return CompositedTransformFollower(
          link: _link,
          targetAnchor: left ? Alignment.topLeft : Alignment.topRight,
          followerAnchor: left ? Alignment.bottomLeft : Alignment.bottomRight,
          offset: Offset(0, -(_liftBy + AppSpacing.s8)),
          child: Align(
            alignment: left ? Alignment.bottomLeft : Alignment.bottomRight,
            child: DockHeightReporter(
              onHeight: (height) => _claim(height + AppSpacing.s8),
              child: _Bubble(text: _shown?.text ?? ''),
            ),
          ),
        );
      },
      child: CompositedTransformTarget(link: _link, child: widget.child),
    );
  }
}

class _Bubble extends StatelessWidget {
  const _Bubble({required this.text});

  final String text;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    return Semantics(
      liveRegion: true,
      label: text,
      excludeSemantics: true,
      child: IgnorePointer(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 240),
          child: DecoratedBox(
            key: DockHintAnchor.bubbleKey,
            decoration: BoxDecoration(
              color: tokens.surfaceRaised,
              borderRadius: BorderRadius.circular(AppRadii.control),
              border: Border.all(color: tokens.borderSubtle),
              boxShadow: AppShadows.canvasTile,
            ),
            child: Padding(
              padding: const EdgeInsets.symmetric(
                horizontal: AppSpacing.s12,
                vertical: AppSpacing.s8,
              ),
              child: Text(
                text,
                maxLines: 2,
                textScaler: MediaQuery.textScalerOf(
                  context,
                ).clamp(maxScaleFactor: 1.3),
                overflow: TextOverflow.ellipsis,
                style: AppText.caption.copyWith(color: tokens.textPrimary),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
