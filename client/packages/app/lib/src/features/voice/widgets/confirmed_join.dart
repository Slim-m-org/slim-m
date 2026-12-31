// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The join both a voice channel's screen and a canvas channel's bar run: the transcription notice, the "open on another device" check, then the join.
library;

import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' show ApiException, TranscriptionNotice;

import '../../../api_failure.dart';
import '../../../providers/sync_controller.dart';
import '../providers/join_press.dart';
import '../providers/join_when_back.dart';
import '../providers/transcription_notice.dart';
import '../providers/voice_elsewhere.dart';
import '../providers/voice_flags.dart';
import 'transcription_notice.dart';

/// How the screen that asked for a join shows its progress and its one question.
class ConfirmedJoinHost {
  const ConfirmedJoinHost({
    required this.dropped,
    required this.checking,
    required this.askJoinHere,
    required this.isSeen,
    required this.leftUnseen,
    this.noticeFailed,
  });

  /// True once the ask is stale or its screen is gone, which ends the join wherever it stands.
  final bool Function() dropped;

  /// Whether the pre-join check is in flight.
  final ValueChanged<bool> checking;

  /// The call is open on another device, in [elsewhere]; [proceed] moves it here.
  final void Function(String elsewhere, VoidCallback proceed) askJoinHere;

  /// Whether the person still has the asking page before them.
  final bool Function() isSeen;

  /// The checks took a while and the page was out of sight by then, so nothing joined.
  final VoidCallback leftUnseen;

  /// Shows why the transcription notice could not be checked, or clears it with null; without it, that failure is rethrown.
  final ValueChanged<JoinHold?>? noticeFailed;
}

/// Runs [join] now, after the one-time transcription notice, or after "Join here" when it would move a call open on another device.
/// A call that came up meanwhile, here or elsewhere, wins over the join.
/// One whose [press] is no longer fresh when the checks are done is made only while the page is seen.
/// A [switching] join already left the other call's decision to the switch prompt, so it only owes the notice.
Future<void> runConfirmedJoin(
  BuildContext context,
  WidgetRef ref, {
  required String channelId,
  required bool isDm,
  required Future<void> Function() join,
  required ConfirmedJoinHost host,
  required JoinPress press,
  bool switching = false,
}) async {
  host.noticeFailed?.call(null);
  Future<void> joinIfMeant() async {
    if (press.isFresh || host.isSeen()) return join();
    host.leftUnseen();
  }

  final passes = isDm
      ? await _serverThere(ref, host)
      : await _passesNotice(context, ref, host, press);
  if (!passes) return;
  if (!context.mounted || host.dropped()) return;
  if (switching) return joinIfMeant();
  host.checking(true);
  final String? elsewhere;
  try {
    elsewhere = await ref.read(voiceElsewhereCheckProvider)(channelId);
  } finally {
    if (!host.dropped()) host.checking(false);
  }
  if (!context.mounted) return;
  final voice = ref.read(voiceFlagsProvider);
  if (host.dropped() || voice.inCallStageFor(channelId)) return;
  if (callBusyElsewhere(voice, channelId)) return;
  if (elsewhere == null) return joinIfMeant();
  host.askJoinHere(elsewhere, () => unawaited(join()));
}

/// A direct message owes no notice, but its join waits for an absent server all the same.
/// Asked only while sync is not live, so an ordinary join costs no request.
Future<bool> _serverThere(WidgetRef ref, ConfirmedJoinHost host) async {
  if (!ref.exists(syncControllerProvider) ||
      ref.read(syncControllerProvider) == SyncStatus.live) {
    return true;
  }
  final noticeFailed = host.noticeFailed;
  if (noticeFailed == null) return true;
  host.checking(true);
  final bool there;
  try {
    there = await answersForNotice(
      ref.read(transcriptionNoticeActionsProvider),
    );
  } finally {
    if (!host.dropped()) host.checking(false);
  }
  if (!there && !host.dropped()) noticeFailed(JoinHold.serverAway);
  return there;
}

/// Whether the join may go on: no notice is owed, or the member read it and chose Join.
Future<bool> _passesNotice(
  BuildContext context,
  WidgetRef ref,
  ConfirmedJoinHost host,
  JoinPress press,
) async {
  final TranscriptionNotice? notice;
  host.checking(true);
  try {
    notice = await noticeForJoin(
      ref.read(transcriptionNoticeActionsProvider),
      dropped: host.dropped,
    );
  } on ApiException catch (error) {
    final noticeFailed = host.noticeFailed;
    if (noticeFailed == null) rethrow;
    if (host.dropped()) return false;
    noticeFailed(
      isServerAway(error) ? JoinHold.serverAway : JoinHold.noticeUnread,
    );
    return false;
  } finally {
    if (!host.dropped()) host.checking(false);
  }
  if (!context.mounted || host.dropped()) return false;
  return notice == null ||
      await askTranscriptionNotice(context, ref, notice, press);
}

/// The words of the two questions a join can ask, shared by the voice screen's prompts and the canvas bar's dialogs.
const switchCallTitle = 'Already in a call';
const switchCallMessage =
    "You're in a call somewhere else. Switching leaves it and "
    'joins this one instead.';
const switchCallConfirm = 'Switch to this call';

/// Where a call open on another device is, for the prompt that moves it here.
String joinHereMessage(String? name) {
  final where = name == null || name.isEmpty ? 'a call' : name;
  return "You're in $where on another device. Joining here moves your "
      'call to this device.';
}

const askFirstTitle = 'This call is not encrypted';
const askFirstConfirm = 'Join anyway';

/// True of every normal call: the question also comes where none was encrypted before.
const askFirstMessage = 'The server can hear this call.';

const joinHereTitle = 'In a call on another device';
const joinHereConfirm = 'Join here';
