// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The pop-up card closes itself once the window has been out of focus for a
/// while, unless something in it would be lost.
library;

import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../providers/app_lifecycle.dart';
import '../../../widgets/close_hold.dart';
import '../../voice/providers/popout_window.dart';

/// How long the window stays unfocused before the card closes.
const Duration memberCardIdleClose = Duration(seconds: 30);

class MemberCardAutoClose extends ConsumerStatefulWidget {
  const MemberCardAutoClose({
    super.key,
    required this.onClose,
    required this.child,
  });

  final VoidCallback onClose;
  final Widget child;

  @override
  ConsumerState<MemberCardAutoClose> createState() =>
      _MemberCardAutoCloseState();
}

class _MemberCardAutoCloseState extends ConsumerState<MemberCardAutoClose> {
  final CloseHolds _holds = {};
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    // Never on a phone, where leaving the app is not looking away from a window.
    if (ref.read(mobileLifecycleHostProvider)) return;
    ref.listenManual(
      appFocusedProvider,
      (_, focused) => focused ? _timer?.cancel() : _arm(),
      fireImmediately: true,
    );
  }

  void _arm() {
    _timer?.cancel();
    _timer = Timer(memberCardIdleClose, _expire);
  }

  void _expire() {
    if (!mounted) return;
    // A dialog or sheet over the card makes its route no longer the current one.
    final covered = ModalRoute.of(context)?.isCurrent == false;
    // A focused pop-out is still this app, though the window the card is in has blurred.
    final popped = ref.read(popOutFocusProvider).any((focused) => focused());
    if (covered || popped || _holds.any((holds) => holds())) return _arm();
    widget.onClose();
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      CloseHoldScope(holds: _holds, child: widget.child);
}
