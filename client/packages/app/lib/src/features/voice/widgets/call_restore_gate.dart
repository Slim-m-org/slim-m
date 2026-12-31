// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Brings back the call this device was in when the app went away: straight
/// back in after the app restarted itself, and after asking when it crashed.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' show ApiException;

import '../../../providers/app_lifecycle.dart' show phonePutAwayProvider;
import '../../../widgets/confirm_dialog.dart';
import '../providers/call_restore.dart';
import '../providers/join_press.dart';
import '../providers/join_when_back.dart';
import '../providers/voice_flags.dart';
import 'transcription_notice.dart';

const callRestoreRejoinKey = Key('call-restore-rejoin');
const callRestoreDismissKey = Key('call-restore-dismiss');

class CallRestoreGate extends ConsumerStatefulWidget {
  const CallRestoreGate({required this.child, super.key});

  final Widget child;

  @override
  ConsumerState<CallRestoreGate> createState() => _CallRestoreGateState();
}

class _CallRestoreGateState extends ConsumerState<CallRestoreGate> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => unawaited(_restore()));
  }

  Future<void> _restore() async {
    final press = JoinPress();
    final found = await ref.read(callToRestoreProvider)();
    if (found == null || !mounted) return;
    var (:call, :channelName) = found;
    var rejoin = call.restart && _isMeant(press);
    if (!rejoin) {
      // Their yes is a press, however the app went away.
      call = call.asked();
      rejoin = await _askToRejoin(channelName, press);
    }
    if (!mounted) return;
    await ref.read(answerCallToRestoreProvider)();
    while (rejoin && mounted) {
      if (!await _noticeAllowsJoin(press)) return;
      if (!mounted || ref.read(voiceFlagsProvider).channelId != null) return;
      if (_isMeant(press)) return ref.read(rejoinRestoredCallProvider)(call);
      call = call.asked();
      rejoin = await _askToRejoin(channelName, press);
    }
  }

  /// A phone put away while the checks were waited for is asked again once it is back in hand.
  bool _isMeant(JoinPress press) =>
      press.isFresh || !ref.read(phonePutAwayProvider);

  /// Asks again while the notice cannot be read, so the call never comes back unannounced.
  Future<bool> _noticeAllowsJoin(JoinPress press) async {
    while (true) {
      try {
        return await confirmTranscriptionNotice(context, ref, press);
      } on ApiException {
        if (!mounted) return false;
        final retry = await confirmChoice(
          context,
          title: 'Could not rejoin the call',
          message: JoinHold.noticeUnread.message,
          confirmLabel: 'Try again',
          cancelLabel: 'Not now',
        );
        if (!retry || !mounted) return false;
        press.renew();
      }
    }
  }

  Future<bool> _askToRejoin(String channelName, JoinPress press) async {
    final rejoin = await confirmChoice(
      context,
      title: 'Rejoin the call?',
      message: 'slim-m closed while you were in $channelName.',
      confirmLabel: 'Rejoin',
      cancelLabel: 'Not now',
      confirmKey: callRestoreRejoinKey,
      cancelKey: callRestoreDismissKey,
    );
    if (rejoin) press.renew();
    return rejoin;
  }

  @override
  Widget build(BuildContext context) {
    ref.watch(callRestoreWatchProvider);
    return widget.child;
  }
}
