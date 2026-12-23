// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Closes a menu about one person in a call once they have left it.
library;

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../providers/call_presence.dart';
import '../providers/voice_flags.dart';

/// Draws nothing; a sheet outlives the tile or row it was opened from, so the menu has to watch for itself.
class CloseWhenGone extends ConsumerStatefulWidget {
  const CloseWhenGone({
    super.key,
    required this.memberId,
    required this.channelId,
    required this.close,
  });

  final String memberId;
  final String channelId;
  final VoidCallback close;

  @override
  ConsumerState<CloseWhenGone> createState() => _CloseWhenGoneState();
}

class _CloseWhenGoneState extends ConsumerState<CloseWhenGone> {
  bool _seen = false;
  bool _closed = false;

  // Leaving your own call ends a menu opened in it, with no roster to ask.
  bool? _inMyCall;

  @override
  Widget build(BuildContext context) {
    final joined = ref.watch(voiceFlagsProvider.select((f) => f.channelId));
    _inMyCall ??= joined == widget.channelId;
    final present = _inMyCall! && joined != widget.channelId
        ? false
        : watchInCall(ref, widget.memberId, widget.channelId);
    if (present == true) {
      _seen = true;
    } else if (present == false && _seen && !_closed) {
      _closed = true;
      WidgetsBinding.instance.addPostFrameCallback((_) => widget.close());
    }
    return const SizedBox.shrink();
  }
}
