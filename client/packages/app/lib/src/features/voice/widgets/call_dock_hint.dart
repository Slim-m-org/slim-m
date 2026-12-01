// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A short bubble above the dock, shown once: which microphone a call
/// opened, and that the share button holds options on a phone.
///
/// The anchor on the control publishes the hint and [DockHintLine] draws it as a row above the dock card, inside
/// the height the dock reports, so the call stage and the canvas leave room for it and it never covers a tile's label.
/// It ignores pointers, never changes the card's own size, and names what it is about in words, so it carries no
/// information a tooltip would have held (docs/design/desktop-vs-mobile.md, never a tooltip on touch).
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../../providers/providers.dart';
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
  Timer? _timer;
  DockHint? _hint;
  DockHint? _shown;
  bool _touch = false;
  bool _started = false;
  bool _published = false;
  int _generation = 0;

  /// Captured now: a disposed state cannot read `ref` again, and what this anchor published must still be cleared.
  late final StateController<({DockHintTarget target, String text})?> _active =
      ref.read(activeDockHintProvider.notifier);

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
    if (_published) {
      final active = _active;
      Future.microtask(() {
        if (active.mounted) active.state = null;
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
      final shown = _shown;
      if (shown == null) {
        if (_published) _active.state = null;
        _published = false;
        return;
      }
      _published = true;
      _active.state = (target: shown.target, text: shown.text);
    });
    if (wanted != null) {
      _timer = Timer(dockHintDuration, () => unawaited(_dismiss(wanted)));
    }
  }

  Future<void> _dismiss(DockHint hint) async {
    final prefs = await ref.read(preferencesProvider.future);
    await hint.remember(prefs);
    if (!mounted) return;
    ref.read(dockHintEpochProvider.notifier).state++;
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(dockHintEpochProvider, (_, _) => unawaited(_resolve()));
    final hint = widget.enabled ? _hint : null;
    _sync(hint?.target == widget.target ? hint : null);
    return widget.child;
  }
}

/// The active hint as a row above the dock card, nothing while there is none.
class DockHintLine extends ConsumerWidget {
  const DockHintLine({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final hint = ref.watch(activeDockHintProvider);
    if (hint == null) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpacing.s8),
      child: Center(child: _Bubble(text: hint.text)),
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
