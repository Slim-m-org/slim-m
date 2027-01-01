// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A voice channel: joining, and the call once you are in it.
///
/// Clicking a voice channel joins it directly. There used to be a lobby
/// screen with a mic/camera pre-toggle and an explicit Join button; the
/// owner asked twice for it to be gone, so a channel arrival auto-joins
/// (`_VoiceScreenState._maybeAutoJoin`) rather than waiting on a tap. The mic
/// and camera still open however `VoiceState.microphoneEnabled` /
/// `cameraEnabled` were last left (see `voice_controller.dart`'s `leave`,
/// which now carries those two fields across the reset), so muting before
/// leaving still means the next join opens muted.
///
/// The one case that still needs an explicit decision is switching calls:
/// arriving at a different voice channel while already connected elsewhere
/// shows `VoiceSwitchPrompt` instead of silently hanging up the first call.
/// An arrival to read or look shows the channel instead, and asks only when
/// its Join is pressed.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_rtc/rtc.dart';

import 'package:go_router/go_router.dart';

import '../../../widgets/bottom_surface.dart';
import '../widgets/voice_strip_indicator.dart';
import '../providers/call_encryption.dart';
import '../providers/call_privacy.dart';
import '../../channels/providers/last_text_channel.dart';
import '../../channels/providers/mounted_channels.dart';
import '../providers/dm_call_ring_again.dart';
import '../providers/join_press.dart';
import '../providers/join_when_back.dart';
import '../providers/transcription_notice.dart';
import '../providers/voice_call_history.dart';
import '../providers/voice_controller.dart';
import '../providers/voice_elsewhere.dart';
import '../providers/voice_flags.dart';
import '../../../sync/providers/sync_status.dart' show syncResyncProvider;
import '../../../routing/breakpoints.dart';
import '../../../routing/pane_room.dart';
import '../../../routing/call_press.dart';
import '../../../routing/routes.dart';
import '../widgets/call_page_seen.dart';
import '../widgets/confirmed_join.dart';
import 'call_details_pane.dart';
import '../../canvas/screens/canvas_pane.dart' show canvasOpenProvider;
import 'voice_stage_view.dart';
import 'voice_text_pane.dart';

class VoiceScreen extends ConsumerStatefulWidget {
  const VoiceScreen({
    required this.channelId,
    this.isDm = false,
    this.openChat = false,
    this.openDetails = false,
    super.key,
  });

  final String channelId;

  /// Arrived to read the channel's chat - a tapped notification for a message
  /// in it - rather than to talk: the chat opens and the call is not joined,
  /// because joining a call must be a deliberate act. Join stays one tap away
  /// on the same screen. Picking the channel from the rail arrives without
  /// this and joins directly, as it always has.
  final bool openChat;

  /// Arrived to look over the channel's calls - its row menu's View details -
  /// rather than to talk: the page shows them with Join beside them, and the
  /// call is not joined. Already in this call, its details open instead.
  final bool openDetails;

  /// Whether this is a DM's call rather than a real voice channel's, so the
  /// rejoin screen can say "Call" instead of "Voice channel".
  final bool isDm;

  @override
  ConsumerState<VoiceScreen> createState() => _VoiceScreenState();
}

/// The channel whose screen handed over to its canvas after its join was
/// already settled, so the remount when the canvas closes is not an arrival.
final _canvasHandoffProvider = StateProvider<String?>((ref) => null);

class _VoiceScreenState extends ConsumerState<VoiceScreen> {
  /// The channel id an automatic join has already been requested for, so a
  /// failure - or an explicit hang-up, which leaves this same screen still
  /// mounted - does not retry itself on every rebuild. Reset only by
  /// [_arrive]: when [widget]'s own channel changes, which is what makes
  /// revisiting the same channel a fresh attempt again, and when
  /// [VoiceScreen.openChat] or [VoiceScreen.openDetails] flips, so the rail's
  /// pick of a channel that was opened to read or look over still joins.
  String? _autoJoinedFor;

  /// The press that opened this page, while its join is owed.
  CallPress? _press;

  /// The channel this account is in on another device, while its prompt waits.
  String? _elsewhere;
  VoidCallback? _confirmedJoin;
  bool _checking = false;

  /// Whether the check under way is the switch prompt's own, which then shows it.
  bool _switching = false;

  /// Why nothing joined yet: the transcription notice could not be checked.
  late final _hold = JoinWhenBack(
    isBack: () =>
        answersForNotice(ref.read(transcriptionNoticeActionsProvider)),
    isLookedAt: _isSeen,
    onGivenUp: () => setState(() {}),
  );

  bool _isSeen({bool pressed = false}) =>
      mounted &&
      isCallPageSeen(context, ref, widget.channelId, pressed: pressed);

  /// The join a press on the page asked for while in another call, waiting on the switch prompt.
  Future<void> Function()? _switchJoin;

  /// Bumped by each pre-join check, a Cancel and an arrival, so a check that answers late knows it was dropped.
  int _check = 0;

  /// Read once: dispose may no longer use ref.
  late final _open = ref.read(openVoiceChannelsProvider);

  @override
  void initState() {
    super.initState();
    _open.register(widget.channelId);
    _arrive();
  }

  @override
  void didUpdateWidget(covariant VoiceScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.channelId != widget.channelId) {
      _open
        ..register(widget.channelId)
        ..unregister(oldWidget.channelId);
    }
    if (oldWidget.channelId != widget.channelId ||
        oldWidget.openChat != widget.openChat ||
        oldWidget.openDetails != widget.openDetails) {
      _arrive();
    }
  }

  @override
  void dispose() {
    _hold.cancel();
    _open.unregister(widget.channelId);
    super.dispose();
  }

  /// A fresh arrival owes an automatic join, unless the member came to read
  /// or look: then it counts as already attempted, and the chat or the
  /// channel's calls show instead.
  void _arrive() {
    // Closing the canvas remounts this screen with no memory; the handoff carries it across, however long the canvas was open.
    final handedOff = ref.read(_canvasHandoffProvider) == widget.channelId;
    final looking = widget.openChat || widget.openDetails;
    _press = looking || handedOff
        ? null
        : takeCallPress(context, widget.channelId);
    _autoJoinedFor = _press == null ? widget.channelId : null;
    _check++;
    _checking = false;
    _hold.clear();
    _elsewhere = null;
    _confirmedJoin = null;
    _switchJoin = null;
    final channelId = widget.channelId;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (handedOff) ref.read(_canvasHandoffProvider.notifier).state = null;
      // A phone has no docked pane to remember, so an arrival starts on the call unless it came to read.
      final compact = LayoutClass.of(context) == LayoutClass.compact;
      if (looking || compact) {
        ref.read(voiceChatPaneVisibleProvider.notifier).state = widget.openChat;
      }
      final inCall = ref.read(voiceFlagsProvider).inCallStageFor(channelId);
      if (widget.openDetails && inCall) _showDetails();
    });
  }

  /// Opens the call's details, docked or as a sheet, unless already docked open.
  void _showDetails() {
    if (callDetailsDocks(context) && ref.read(callDetailsOpenProvider)) return;
    toggleCallDetails(context, ref, widget.channelId);
  }

  void _maybeAutoJoin(VoiceController controller) {
    if (_autoJoinedFor == widget.channelId) return;
    _autoJoinedFor = widget.channelId;
    final channelId = widget.channelId;
    final opened = _press;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      unawaited(
        _joinConfirmed(() => controller.join(channelId), opened: opened),
      );
    });
  }

  /// Runs [join] now, after the one-time transcription notice, or after "Join here" when it would move a call open on another device.
  /// A call that came up meanwhile, here or elsewhere, wins over the join.
  /// A [switching] join already left the other call's decision to the switch prompt, so it only owes the notice.
  /// One owed to the press that [opened] the page is not made once that is over.
  /// With [until] nobody pressed for it now: it is the join of a wait that ends then. [press] is given for one made earlier than now.
  Future<void> _joinConfirmed(
    Future<void> Function() join, {
    bool switching = false,
    DateTime? until,
    JoinPress? press,
    CallPress? opened,
    bool ring = false,
    String? spent,
  }) {
    final check = ++_check;
    _switching = switching;
    final channelId = widget.channelId;
    final spentRing = widget.isDm
        ? spent ?? endedDmRing(ref, channelId) ?? ''
        : '';
    // A join made late rings too: the ring at the press met the same absent server.
    final rings = ring || (widget.isDm && until != null);
    final controller = ref.read(voiceControllerProvider.notifier);
    Future<void> attempt() =>
        rings ? joinAndRingDm(ref, channelId, join, spent: spentRing) : join();
    Future<void> call() async {
      if (opened?.isOver ?? false) return;
      await (until == null ? attempt() : controller.joinWaited(until, attempt));
    }

    return runConfirmedJoin(
      context,
      ref,
      channelId: channelId,
      isDm: widget.isDm,
      switching: switching,
      press: until == null ? press ?? JoinPress() : JoinPress.none(),
      join: call,
      host: ConfirmedJoinHost(
        dropped: () => !mounted || check != _check,
        checking: (checking) => setState(() => _checking = checking),
        isSeen: () => _isSeen(pressed: until == null),
        leftUnseen: () {
          _autoJoinedFor = channelId;
          setState(
            () => _hold.set(
              until == null ? JoinHold.leftPage : JoinHold.serverAway,
            ),
          );
        },
        askJoinHere: (elsewhere, _) => setState(() {
          _elsewhere = elsewhere;
          // Their yes is a press of its own, however long the join before it waited.
          _confirmedJoin = () => unawaited(attempt());
        }),
        noticeFailed: (hold) {
          if (hold == null) {
            if (_hold.message != null) setState(_hold.clear);
            return;
          }
          _autoJoinedFor = channelId;
          // A switch leaves a call that is up, so it is never made behind anybody's back.
          final later = hold == JoinHold.serverAway && !switching;
          void again(DateTime until) => unawaited(
            _joinConfirmed(join, until: until, ring: ring, spent: spentRing),
          );
          setState(
            () => _hold.set(hold, join: later ? again : null, until: until),
          );
        },
      ),
    );
  }

  void _joinHere() {
    final join = _confirmedJoin;
    setState(() {
      _elsewhere = null;
      _confirmedJoin = null;
    });
    join?.call();
  }

  /// Drops a pending check; only a join of this channel that is not yet up is left.
  void _cancelJoin(VoiceController controller) {
    _check++;
    _hold.cancel();
    _autoJoinedFor = widget.channelId;
    setState(() => _checking = false);
    final voice = ref.read(voiceFlagsProvider);
    if (voice.channelId == widget.channelId && !voice.callLive) {
      unawaited(controller.leave());
    }
  }

  void _cancelJoinHere() => setState(() {
    _elsewhere = null;
    _confirmedJoin = null;
  });

  /// The switch prompt's own confirm action: marked as attempted the same
  /// way an automatic join is, so a failure lands on the rejoin screen
  /// rather than looping back into another switch prompt.
  void _switchNow(VoiceController controller) {
    _autoJoinedFor = widget.channelId;
    // In a private chat the first ring may have run out while the prompt waited, so this calls again like a rejoin.
    final ring = widget.isDm && _switchJoin == null;
    final join = _switchJoin ?? () => controller.join(widget.channelId);
    unawaited(
      _joinConfirmed(
        () {
          _switchJoin = null;
          return join();
        },
        switching: true,
        ring: ring,
      ),
    );
  }

  /// Back to the page a press on its Join came from, still in the other call.
  void _cancelSwitch() {
    _check++;
    setState(() {
      _checking = false;
      _switchJoin = null;
    });
  }

  /// The idle pane's join: muted unless [withMic], marked as attempted like a
  /// rejoin. In another call it asks first, since joining leaves that call.
  void _joinMuted(
    VoiceController controller, {
    bool withMic = false,
    VoidCallback? justBefore,
  }) {
    _autoJoinedFor = widget.channelId;
    final channelId = widget.channelId;
    Future<void> join() {
      justBefore?.call();
      return withMic
          ? controller.join(channelId)
          : controller.joinMuted(channelId);
    }

    if (callBusyElsewhere(ref.read(voiceFlagsProvider), channelId)) {
      setState(() => _switchJoin = join);
      return;
    }
    unawaited(_joinConfirmed(join));
  }

  /// A DM's first ring is spent once it was declined or timed out, so a rejoin calls again.
  void _rejoin(VoiceController controller) {
    final channelId = widget.channelId;
    unawaited(
      _joinConfirmed(() => controller.join(channelId), ring: widget.isDm),
    );
  }

  /// Joins a normal call as its person just agreed to; the yes counts only once the join begins.
  void _joinNormal(VoiceController controller) {
    final encryption = ref.read(callEncryptionProvider.notifier);
    final channelId = widget.channelId;
    void agree() => encryption.agreeTo(channelId);
    if (!widget.isDm) {
      final withMic = !controller.lastJoinMuted;
      return _joinMuted(controller, withMic: withMic, justBefore: agree);
    }
    Future<void> join() {
      agree();
      return controller.join(channelId);
    }

    unawaited(_joinConfirmed(join, ring: true));
  }

  /// Owner: the rejoin screen after a hang-up is a "useless screen". On a
  /// phone a hang-up returns to the last text channel (the shell shows the
  /// recap toast, see `listenForHangUpRecap`); a dropped or failed call never sets `justLeftAt`, so it keeps
  /// the rejoin screen. Wide layouts keep the stage beside the rail.
  void _returnAfterHangUp(VoiceFlags? before, VoiceFlags now) {
    if (widget.isDm || before?.justLeftAt == now.justLeftAt) return;
    if (now.justLeftChannelId != widget.channelId || now.justLeftAt == null) {
      return;
    }
    // The details under the recap are for the call just ended, not one picked earlier.
    ref.read(selectedVoiceCallProvider(widget.channelId).notifier).state = null;
    if (LayoutClass.of(context) != LayoutClass.compact) return;
    final last = ref.read(lastTextChannelProvider);
    context.go(last == null ? Routes.channels : Routes.channel(last));
  }

  bool _justLeftThis(VoiceFlags voice) {
    final leftAt = voice.justLeftAt;
    return voice.justLeftChannelId == widget.channelId &&
        leftAt != null &&
        DateTime.now().difference(leftAt) < VoiceState.rejoinGuardWindow;
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(canvasOpenProvider, (_, open) {
      if (open == widget.channelId && _autoJoinedFor == widget.channelId) {
        ref.read(_canvasHandoffProvider.notifier).state = widget.channelId;
      }
    });
    ref.listen<VoiceFlags>(voiceFlagsProvider, _returnAfterHangUp);
    ref.listen(syncResyncProvider, (_, _) => unawaited(_hold.askNow()));
    ref.listen(voiceRejoinRequestProvider, (_, request) {
      if (request?.channelId != widget.channelId) return;
      final controller = ref.read(voiceControllerProvider.notifier);
      unawaited(
        _joinConfirmed(
          () => controller.join(widget.channelId),
          press: request!.press,
        ),
      );
    });
    ref.listen(callDetailsRequestProvider, (_, request) {
      if (request?.channelId != widget.channelId) return;
      if (ref.read(voiceFlagsProvider).inCallStageFor(widget.channelId)) {
        _showDetails();
      }
    });
    final voice = ref.watch(voiceFlagsProvider);
    final controller = ref.read(voiceControllerProvider.notifier);
    final channelId = widget.channelId;
    final inThisChannel = voice.channelId == channelId;
    final connectedHere =
        inThisChannel && voice.state == VoiceSessionState.connected;
    final connectingHere =
        inThisChannel && voice.state == VoiceSessionState.connecting;
    // Without this, `join`'s own in-flight window (see its own comment) reads as `attemptedThis` and briefly flashes the rejoin screen.
    final joiningHere = inThisChannel && voice.joining;
    final busyElsewhere = callBusyElsewhere(voice, channelId);
    // The same canvas-pane remount that connectedHere guards against also
    // wipes this memory when the user hung up *before* closing the canvas:
    // `leave()` nulls `voice.channelId`, so the remounted screen cannot read
    // connectedHere at all. `justLeftChannelId` is what survives that instead
    // - see VoiceState.rejoinGuardWindow for how long it is trusted.
    final justLeftThis = _justLeftThis(voice);
    // Mounting already connected is not a fresh arrival, and this screen is
    // remounted with an empty [_autoJoinedFor] every time the canvas pane
    // swaps in and back out - without this, hanging up after that round trip
    // reads as an arrival and auto-joins the call straight back. Latching
    // justLeftThis in here too means a widget that stays mounted past
    // VoiceState.rejoinGuardWindow keeps reading as already attempted,
    // rather than flipping to a fresh arrival once the window lapses under it.
    if (connectedHere || justLeftThis) _autoJoinedFor = channelId;
    final attemptedThis = _autoJoinedFor == channelId;

    // `join` never clears `channelId` on error, so an error only ever belongs here.
    final joinError = inThisChannel && voice.state == VoiceSessionState.failed
        ? voice.error
        : null;
    final errorMessage = _hold.message ?? joinError;
    final canRetry = joinError == null || voice.retryable;

    // A rejoin in progress stays on the call stage rather than the full-screen
    // connecting spinner: the bounded auto-rejoin behind it is still trying,
    // and the grid, filmstrip and controls it already had are worth more
    // than a blank screen while that happens. See VoiceInCall's own banner.
    final stage = voice.inCallStageFor(channelId)
        ? 'call'
        : voiceWaitingStage(
            elsewhere: _elsewhere != null,
            connecting: connectingHere || joiningHere,
            checking: _checking,
            looking: widget.openChat || widget.openDetails,
            switchPressed: _switchJoin != null,
            busyElsewhere: busyElsewhere,
            attempted: attemptedThis,
            asks: ref.watch(callAsksFirstProvider(channelId)),
          );

    if (stage == 'joining') _maybeAutoJoin(controller);

    final callBody = VoiceStageView(
      stage: stage,
      channelId: channelId,
      isDm: widget.isDm,
      voice: voice,
      connectingHere: connectingHere,
      elsewhereChannelId: _elsewhere,
      cameToRead: widget.openChat,
      errorMessage: errorMessage,
      canRetry: canRetry,
      holdMessage: _hold.message,
      switchBusy: _checking && _switching,
      onCancelJoin: () => _cancelJoin(controller),
      onJoinHere: _joinHere,
      onCancelJoinHere: _cancelJoinHere,
      onSwitch: () => _switchNow(controller),
      onCancelSwitch: _switchJoin == null ? null : _cancelSwitch,
      onJoinMuted: ({withMic = false}) =>
          _joinMuted(controller, withMic: withMic),
      onJoinNormal: () => _joinNormal(controller),
      onRejoin: () => _rejoin(controller),
      onStopWaiting: _hold.waiting ? () => setState(_hold.clear) : null,
    );

    // DmCallPane's own conversation already covers text for a DM's call; only a real voice channel gets the docked/tabbed pane below.
    if (widget.isDm) return callBody;
    return VoiceCallWithChatPane(
      channelId: channelId,
      docks: PaneRoom.sidePaneDocks(context),
      call: callBody,
      details: stage == 'call' ? CallDetailsPanel(channelId: channelId) : null,
      // The compact shell carries this strip itself; a wider one has none, and a call must always be endable.
      underChat: LayoutClass.of(context).showsBothPanes
          ? BottomSurface(
              child: VoiceStripIndicator(
                beforeReturn: voice.channelId == channelId
                    ? () =>
                          ref
                                  .read(voiceChatPaneVisibleProvider.notifier)
                                  .state =
                              false
                    : null,
              ),
            )
          : null,
    );
  }
}
