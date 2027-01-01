// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Joins a canvas channel's call from its board and stays on the board.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_data/data.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../../widgets/confirm_dialog.dart';
import '../../channels/providers/channel_by_id_provider.dart';
import '../providers/canvas_join_hold.dart';
import '../../voice/providers/join_press.dart';
import '../../voice/providers/join_when_back.dart';
import '../../voice/providers/call_encryption.dart';
import '../../voice/providers/call_privacy.dart';
import '../../voice/providers/voice_controller.dart';
import '../../voice/providers/voice_flags.dart';
import '../../voice/providers/voice_roster.dart';
import '../../voice/widgets/call_page_seen.dart';
import '../../voice/widgets/confirmed_join.dart';

/// Whether [channelId] is a canvas channel hosting a call this device is not in, so its bar offers to join it.
final canvasJoinCallOfferedProvider = Provider.autoDispose.family<bool, String>(
  (ref, channelId) {
    final hosts = ref.watch(
      channelByIdProvider(channelId).select((c) {
        final row = c.valueOrNull;
        return row != null && row.isCanvasChannel && row.hostsCall;
      }),
    );
    return hosts &&
        !ref.watch(
          voiceFlagsProvider.select((voice) => voice.inCallStageFor(channelId)),
        );
  },
);

/// Whether a join the board started is under way, shared by Join call and Rejoin.
final canvasJoinBusyProvider = StateProvider.autoDispose.family<bool, String>(
  (ref, channelId) => false,
);

/// Every join the board makes, Join call and Rejoin alike, one at a time: the
/// confirmed join, after the switch prompt when it would leave another call.
/// [press] is given for one made earlier than now, and [until] for one that waited for the server.
Future<void> joinCanvasCall(
  BuildContext context,
  WidgetRef ref,
  String channelId, {
  JoinPress? press,
  DateTime? until,
}) async {
  // What follows an await reads the container: the widget and its ref can be gone.
  final container = ProviderScope.containerOf(context, listen: false);
  final busy = canvasJoinBusyProvider(channelId);
  if (container.read(busy)) return;
  container.read(busy.notifier).state = true;
  try {
    await _join(context, ref, container, channelId, press, until);
  } finally {
    container.read(busy.notifier).state = false;
  }
}

Future<void> _join(
  BuildContext context,
  WidgetRef ref,
  ProviderContainer container,
  String channelId,
  JoinPress? pressed,
  DateTime? until,
) async {
  final press = until == null ? pressed ?? JoinPress() : JoinPress.none();
  final hold = canvasJoinHoldProvider(channelId);
  bool seen({bool pressed = false}) =>
      context.mounted &&
      isCallPageSeen(context, ref, channelId, pressed: pressed);
  final switching = callBusyElsewhere(ref.read(voiceFlagsProvider), channelId);
  if (switching) {
    final confirmed = await confirmChoice(
      context,
      title: switchCallTitle,
      message: switchCallMessage,
      confirmLabel: switchCallConfirm,
    );
    if (!confirmed || !context.mounted) return;
    press.renew();
  }
  // A yes to "Join here" is a press of its own, however long the join before it waited.
  var saidHere = false;
  await runConfirmedJoin(
    context,
    ref,
    channelId: channelId,
    isDm: false,
    switching: switching,
    press: press,
    join: () async {
      final controller = container.read(voiceControllerProvider.notifier);
      Future<void> first() => controller.join(channelId);
      final waited = saidHere ? null : until;
      await (waited == null ? first() : controller.joinWaited(waited, first));
      if (context.mounted &&
          await _agreesToNormal(context, container, channelId)) {
        await controller.join(channelId);
      }
      if (context.mounted) _announceJoined(context, container, channelId);
    },
    host: ConfirmedJoinHost(
      dropped: () => !context.mounted,
      checking: (_) {},
      askJoinHere: (elsewhere, proceed) => unawaited(
        _askJoinHere(context, ref, elsewhere, () {
          saidHere = true;
          proceed();
        }),
      ),
      isSeen: () => seen(pressed: until == null),
      leftUnseen: () => container
          .read(hold.notifier)
          .set(
            until == null ? JoinHold.leftPage : JoinHold.serverAway,
            seen: seen,
          ),
      noticeFailed: (why) {
        final held = container.read(hold.notifier);
        if (why == null) return held.clear();
        // A switch leaves a call that is up, so it is never made behind anybody's back.
        final later = why == JoinHold.serverAway && !switching;
        void again(DateTime end) {
          if (!context.mounted) return;
          unawaited(joinCanvasCall(context, ref, channelId, until: end));
        }

        held.set(why, seen: seen, join: later ? again : null, until: until);
      },
    ),
  );
}

Future<void> _askJoinHere(
  BuildContext context,
  WidgetRef ref,
  String elsewhere,
  VoidCallback proceed,
) async {
  final name = ref.read(channelByIdProvider(elsewhere)).valueOrNull?.name;
  final here = await confirmChoice(
    context,
    title: joinHereTitle,
    message: joinHereMessage(name),
    confirmLabel: joinHereConfirm,
  );
  if (here && context.mounted) proceed();
}

/// Whether the join stopped to ask about a normal call where they were encrypted, and the person agreed.
Future<bool> _agreesToNormal(
  BuildContext context,
  ProviderContainer container,
  String channelId,
) async {
  if (!container.read(callAsksFirstProvider(channelId))) return false;
  final agrees = await confirmChoice(
    context,
    title: askFirstTitle,
    message: askFirstMessage,
    confirmLabel: askFirstConfirm,
  );
  if (agrees) {
    container.read(callEncryptionProvider.notifier).agreeTo(channelId);
  } else {
    await container.read(voiceControllerProvider.notifier).leave();
  }
  return agrees && context.mounted;
}

void _announceJoined(
  BuildContext context,
  ProviderContainer container,
  String channelId,
) {
  if (!container.read(voiceFlagsProvider).inCallStageFor(channelId)) return;
  final view = View.maybeOf(context);
  if (view == null) return;
  final direction = Directionality.maybeOf(context) ?? TextDirection.ltr;
  unawaited(
    SemanticsService.sendAnnouncement(view, 'Joined the call', direction),
  );
}

/// The bar's Join call: a labelled button at pointer widths, a touch-sized icon below [compact].
class CanvasJoinCall extends ConsumerWidget {
  const CanvasJoinCall({
    super.key,
    required this.channelId,
    this.compact = false,
  });

  final String channelId;
  final bool compact;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (!ref.watch(canvasJoinCallOfferedProvider(channelId))) {
      return const SizedBox.shrink();
    }
    final inCall =
        ref.watch(currentVoiceRosterProvider(channelId)).valueOrNull?.length ??
        0;
    final busy = ref.watch(canvasJoinBusyProvider(channelId));
    final label = inCall > 0 ? 'Join call, $inCall in the call' : 'Join call';
    if (compact) {
      return AppIconButton(
        icon: AppIcons.startCall,
        semanticLabel: label,
        tooltip: 'Join call',
        size: AppIconButtonSize.touch,
        busy: busy,
        onPressed: busy
            ? null
            : () => unawaited(joinCanvasCall(context, ref, channelId)),
      );
    }
    return AppButton(
      label: 'Join call',
      semanticLabel: label,
      icon: AppIcons.startCall,
      variant: AppButtonVariant.soft,
      size: AppButtonSize.sm,
      busy: busy,
      onPressed: busy
          ? null
          : () => unawaited(joinCanvasCall(context, ref, channelId)),
    );
  }
}
