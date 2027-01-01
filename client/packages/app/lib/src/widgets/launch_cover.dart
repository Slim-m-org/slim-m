// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The phone's launch splash held over the app while the app builds beneath
/// it, then faded out, so the home is already drawn when it shows.
library;

import 'package:flutter/widgets.dart';
import 'package:slimm_design_system/design_system.dart';

/// Tells the app under a [LaunchCover] that nobody can see it yet.
class LaunchCovered extends InheritedWidget {
  const LaunchCovered({super.key, required this.covered, required super.child});

  final bool covered;

  static bool of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<LaunchCovered>()?.covered ??
      false;

  @override
  bool updateShouldNotify(LaunchCovered old) => covered != old.covered;
}

class LaunchCover extends StatefulWidget {
  const LaunchCover({
    super.key,
    required this.covered,
    required this.cover,
    required this.child,
  });

  /// Once false it never covers again; the fade runs once and the cover leaves the tree.
  final bool covered;
  final Widget cover;
  final Widget child;

  @override
  State<LaunchCover> createState() => _LaunchCoverState();
}

class _LaunchCoverState extends State<LaunchCover> {
  late bool _mounted = widget.covered;

  void _gone() {
    if (!widget.covered && _mounted) setState(() => _mounted = false);
  }

  @override
  Widget build(BuildContext context) {
    final duration = AppMotion.reduced(context, AppMotion.slow);
    if (_mounted && !widget.covered && duration == Duration.zero) {
      _mounted = false;
    }
    // Two apps side by side otherwise share no Directionality, and focus traversal null-checks one when the view gains focus.
    return Directionality(
      textDirection: TextDirection.ltr,
      child: Stack(
        fit: StackFit.expand,
        children: [
          // Hidden from assistive tech while covered, or a screen reader walks a home nobody can see yet.
          ExcludeSemantics(
            excluding: widget.covered,
            child: LaunchCovered(covered: widget.covered, child: widget.child),
          ),
          if (_mounted)
            IgnorePointer(
              ignoring: !widget.covered,
              child: AnimatedOpacity(
                opacity: widget.covered ? 1 : 0,
                duration: duration,
                curve: AppMotion.exit,
                onEnd: _gone,
                // The splash's focus nodes outlive its render objects for the frame it leaves; traversal must not read them.
                child: FocusScope(skipTraversal: true, child: widget.cover),
              ),
            ),
        ],
      ),
    );
  }
}
