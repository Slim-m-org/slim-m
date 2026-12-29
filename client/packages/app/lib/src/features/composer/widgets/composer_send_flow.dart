// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What Send does in the composer: queue behind running uploads, hand a typed
/// command to [ComposerCommandRun], or post the text with the staged files,
/// and the same for a recorded voice message.
library;

import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' show AppCommand;

import '../providers/command_refused.dart';
import '../../settings/providers/ui_sound_settings.dart'
    show messageSentSignalProvider;
import 'composer_attachments.dart';
import 'composer_command_run.dart';
import 'composer_offers.dart';
import 'composer_send_gate.dart';

/// What [ComposerSendFlow] needs from the composer. The closures read the
/// composer's current widget and state, which a send outlives.
class ComposerSendHost {
  const ComposerSendHost({
    required this.ref,
    required this.channelId,
    required this.controller,
    required this.replyToId,
    required this.onSend,
    required this.onQueueSend,
    required this.onTakeLine,
    required this.onCommandPosted,
    required this.attachments,
    required this.gate,
    required this.offers,
    required this.gifSearchEnabled,
    required this.isMounted,
    required this.rebuild,
    required this.commandError,
    required this.clearMentionHelp,
    required this.openGif,
    required this.openAppCommand,
  });

  final WidgetRef ref;
  final String Function() channelId;
  final TextEditingController Function() controller;
  final String? Function() replyToId;
  final Future<void> Function(StagedSend) Function() onSend;
  final Future<void> Function(StagedSend) Function()? Function() onQueueSend;
  final Future<void> Function(StagedSend) Function(String line) Function()
  onTakeLine;
  final VoidCallback? Function() onCommandPosted;
  final AttachmentStagingController Function() attachments;
  final ComposerSendGate Function() gate;
  final ComposerOffers Function() offers;
  final bool Function() gifSearchEnabled;
  final bool Function() isMounted;
  final void Function([VoidCallback? change]) rebuild;

  /// Shows [message] as the command error, or clears it when null.
  final void Function(String? message) commandError;
  final VoidCallback clearMentionHelp;
  final void Function(String query) openGif;
  final void Function(AppCommand command) openAppCommand;
}

class ComposerSendFlow {
  ComposerSendFlow(this._host);

  final ComposerSendHost _host;
  final commands = ComposerCommandRun();

  bool get _isCommandText => _host.controller().text.trimLeft().startsWith('/');

  /// Whether Send now waits for running uploads instead of being refused.
  bool get queuesSend =>
      _host.onQueueSend() != null && _host.gate().canQueue && !_isCommandText;

  /// Takes the text and reply at Send, so the clip goes to the channel it was recorded in even after a switch.
  Future<void> Function(StagedSend)? takeVoiceSend() {
    final gate = _host.gate();
    final canTake =
        _host.onQueueSend() != null &&
        !commands.running &&
        gate.stats.overBy == null &&
        gate.slowModeRemaining <= 0 &&
        !_isCommandText;
    return canTake ? _host.onQueueSend()!() : null;
  }

  /// Without a taken send it goes out only from the channel it was recorded in; after a switch it waits there.
  void sendVoice(
    AttachmentStagingController staging,
    Future<void> Function(StagedSend)? taken,
  ) {
    final onScreen =
        _host.isMounted() && identical(staging, _host.attachments());
    if (taken != null) {
      staging.queueSend(taken);
      if (_host.isMounted()) {
        if (onScreen) _playSentCue();
        _host.rebuild();
      }
    } else if (onScreen) {
      unawaited(send());
    }
  }

  void _playSentCue() =>
      _host.ref.read(messageSentSignalProvider.notifier).state++;

  Future<void> send() async {
    if (queuesSend) {
      _host.attachments().queueSend(_host.onQueueSend()!());
      _host.rebuild();
      return;
    }
    if (!_host.gate().canSend) return;
    final staging = _host.attachments();
    final channelId = _host.channelId();
    final controller = _host.controller();
    final offers = _host.offers();
    final done = commands.run(
      ref: _host.ref,
      channelId: channelId,
      controller: controller,
      apps: offers.apps,
      commands: offers.slashCommands,
      hasStagedFile: !staging.isEmpty,
      gifSearchEnabled: _host.gifSearchEnabled(),
      isMounted: () => _host.isMounted() && _host.channelId() == channelId,
      takeLine: _host.onTakeLine(),
      openGif: _host.openGif,
      clearError: () => _host.commandError(null),
      onPosted: () => _host.onCommandPosted()?.call(),
      replyToId: _host.replyToId(),
      appCommand: offers.appCommandIn(controller.text),
      openAppCommand: _host.openAppCommand,
      fail: _host.commandError,
    );
    _host.rebuild();
    final handled = await done;
    if (_host.isMounted()) {
      handled ? _host.rebuild() : _host.commandError(null);
    }
    if (handled) return;
    try {
      await staging.sendReady(commands.takeLineSend() ?? _host.onSend());
    } on CommandRefused catch (refused) {
      return _host.commandError(refused.reason);
    }
    if (_host.isMounted()) {
      _playSentCue();
      _host.rebuild(_host.clearMentionHelp);
    }
  }
}
