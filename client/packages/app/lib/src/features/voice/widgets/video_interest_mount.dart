// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Tells the call a video tile is on screen for as long as it is mounted and
/// not covered ([VideoCoveredScope]).
library;

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../providers/video_interest_relay.dart';

/// Says that the tiles below are built but hidden from view, so their video
/// need not be received; sound is unaffected.
class VideoCoveredScope extends InheritedWidget {
  const VideoCoveredScope({
    super.key,
    required this.covered,
    required super.child,
  });

  final bool covered;

  static bool of(BuildContext context) =>
      context
          .dependOnInheritedWidgetOfExactType<VideoCoveredScope>()
          ?.covered ??
      false;

  @override
  bool updateShouldNotify(VideoCoveredScope oldWidget) =>
      covered != oldWidget.covered;
}

class VideoInterestMount extends ConsumerStatefulWidget {
  const VideoInterestMount({
    super.key,
    required this.tileKey,
    required this.child,
  });

  /// The tile's `<kind>:<identity>` key.
  final String tileKey;
  final Widget child;

  @override
  ConsumerState<VideoInterestMount> createState() => _VideoInterestMountState();
}

class _VideoInterestMountState extends ConsumerState<VideoInterestMount> {
  late VideoInterestRelay _relay;
  VoidCallback? _release;
  bool _covered = false;

  @override
  void initState() {
    super.initState();
    _relay = ref.read(videoInterestRelayProvider);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _covered = VideoCoveredScope.of(context);
    if (_covered) {
      _release?.call();
      _release = null;
    } else {
      _release ??= _relay.mount(widget.tileKey);
    }
  }

  @override
  void didUpdateWidget(covariant VideoInterestMount oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.tileKey == widget.tileKey) return;
    _release?.call();
    _release = _covered ? null : _relay.mount(widget.tileKey);
  }

  @override
  void dispose() {
    _release?.call();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
