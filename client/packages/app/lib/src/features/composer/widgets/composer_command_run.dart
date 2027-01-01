// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What the composer does with a typed `/command` on send, apart from the
/// ordinary message: `/gif` opens the picker, `/tts` speaks the line, a bot's
/// command runs or opens its form, and a module command or app runs. Kept out of the composer's State so the whole
/// path is one class with its own in-flight flag.
library;

import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' show App, AppCommand, SlashCommand;

import '../../../ids.dart';
import '../../../providers/server_info.dart';
import '../../app_commands/providers/app_command_runs.dart';
import '../../channels/providers/channel_permissions.dart';
import '../providers/tts_speak.dart';
import 'composer_attachments.dart' show StagedSend;
import 'composer_gif_command.dart';
import 'composer_slash.dart';
import 'composer_tts_command.dart';

class ComposerCommandRun {
  final _launchId = RetryId(newMessageId);

  /// True while a command awaits its result, so a second send cannot rerun it.
  bool running = false;
  final _failures = TtsFailureWatch();

  /// Reports through [fail] when a `/tts` line typed in [channelId] failed after it was accepted.
  void watchFailures(
    WidgetRef ref,
    String channelId,
    void Function(String message) fail,
  ) => _failures.bind(ref, channelId, () => fail("Couldn't speak that line."));

  void dispose() => _failures.release();

  Future<void> Function(StagedSend)? _lineSend;

  /// The send of a spoken `/tts` line, once, for the ordinary send step that follows [run].
  Future<void> Function(StagedSend)? takeLineSend() {
    final send = _lineSend;
    _lineSend = null;
    return send;
  }

  /// Handles the command typed in [controller], if it is one; [appCommand] is
  /// a bot's command that the text names and nothing more. True when the
  /// send is finished here; false when the text is an ordinary message, or a
  /// spoken `/tts` line whose send [takeLineSend] hands over.
  Future<bool> run({
    required WidgetRef ref,
    required String channelId,
    required TextEditingController controller,
    required List<App> apps,
    required List<SlashCommand> commands,
    required bool hasStagedFile,
    required bool gifSearchEnabled,
    required bool Function() isMounted,
    required Future<void> Function(StagedSend) Function(String line) takeLine,
    required void Function(String query) openGif,
    required void Function() clearError,
    required void Function() onPosted,
    required void Function(String message) fail,
    String? replyToId,
    AppCommand? appCommand,
    required ValueChanged<AppCommand> openAppCommand,
  }) async {
    final gifQuery = gifSearchEnabled && !hasStagedFile
        ? gifCommandQuery(controller.text)
        : null;
    if (gifQuery != null) {
      controller.clear();
      openGif(gifQuery);
      return true;
    }
    if (!hasStagedFile && _gifRefused(ref, channelId, controller.text)) {
      fail(noFilesHereNotice);
      return true;
    }
    if (appCommand != null && !hasStagedFile) {
      controller.clear();
      if (_asksFirst(appCommand)) {
        openAppCommand(appCommand);
      } else {
        unawaited(
          ref
              .read(appCommandRunsProvider.notifier)
              .run(
                AppCommandCall(
                  channelId: channelId,
                  command: appCommand,
                  name: appCommand.name,
                ),
              ),
        );
      }
      return true;
    }
    running = true;
    try {
      final spoken = await speakComposedTts(
        ref: ref,
        channelId: channelId,
        controller: controller,
        isMounted: isMounted,
        takeLine: takeLine,
        fail: fail,
      );
      if (spoken.handled) return true;
      _lineSend = spoken.send;
      if (_lineSend != null) return false;
      if (!isMounted()) return true;
      return await runComposedCommand(
        ref: ref,
        launchId: _launchId,
        channelId: channelId,
        controller: controller,
        apps: apps,
        commands: commands,
        hasStagedFile: hasStagedFile,
        isMounted: isMounted,
        clearError: clearError,
        onPosted: onPosted,
        replyToId: replyToId,
        fail: fail,
      );
    } finally {
      running = false;
    }
  }

  /// Whether [command] cannot run on its name alone.
  static bool _asksFirst(AppCommand command) =>
      command.options.any((o) => o.required || o.type.isNested);
}

/// Whether [text] asks for a GIF here and only the right to send files is missing.
bool _gifRefused(WidgetRef ref, String channelId, String text) =>
    gifCommandQuery(text) != null &&
    (ref.read(serverInfoProvider).valueOrNull?.gifSearchEnabled ?? false) &&
    !ref.read(mayAttachProvider(channelId));
