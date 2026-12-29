// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The way of a Slack export to the server: which file was chosen, and how far
/// it is. It goes on while other pages are open and waits out a lost connection.
library;

import 'dart:async';
import 'dart:math' as math;

import 'package:file_picker/file_picker.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart';

import '../../../api_failure.dart';
import '../../../picker_defaults.dart';
import '../../../picker_extensions.dart';
import '../../../providers/providers.dart';
import '../../../providers/server_info.dart';
import '../../../whats_new/whats_new_content.dart' show compareVersions;
import '../../composer/providers/picker_holders.dart';
import 'move_server.dart';
import '../../../providers/session_scope.dart';

/// Whether this server can copy a Slack workspace.
final slackOfferedProvider = Provider<bool>(
  (ref) =>
      ref
          .watch(serverInfoProvider)
          .valueOrNull
          ?.capabilities
          ?.contains(slackImport) ??
      false,
);

/// The first server version that reads an export.
const _slackSince = '0.134.0';

/// Whether the server is too old for Slack, rather than having it switched off.
final slackNeedsUpdateProvider = Provider<bool>((ref) {
  final version = ref.watch(serverInfoProvider).valueOrNull?.version;
  return version != null &&
      !ref.watch(slackOfferedProvider) &&
      compareVersions(version, _slackSince) < 0;
});

/// An export somebody chose; [source] reads it in parts, as it can be large.
typedef SlackFile = ({String name, int size, UploadSource source});

const _readAtOnce = 1024 * 1024;

/// Injectable because `file_picker` has no platform implementation under test.
final slackFilePickerProvider = Provider<Future<SlackFile?> Function()>(
  (ref) => _pickExport,
);

Future<SlackFile?> _pickExport() async {
  final files = await pickFilesFromStartFolder(
    (start) => FilePicker.pickFiles(
      dialogTitle: 'Choose the export from Slack',
      initialDirectory: start,
      type: FileType.custom,
      allowedExtensions: pickerExtensions(const ['zip']),
    ),
  );
  final file = files.firstOrNull;
  if (file == null) return null;
  final read = file.xFile;
  final size = await read.length();
  // A browser hands over the whole range at once, so it is asked for little.
  Stream<List<int>> from(int offset) async* {
    for (var at = offset; at < size; at += _readAtOnce) {
      yield* read.openRead(at, math.min(at + _readAtOnce, size));
    }
  }

  return (
    name: file.name,
    size: size,
    source: UploadSource(open: () => from(0), openAt: from),
  );
}

/// A file on its way for the copy [importId].
class SlackUpload {
  const SlackUpload({
    required this.importId,
    this.sent = 0,
    this.isWaiting = false,
    this.failure,
  });

  final String importId;
  final int sent;

  /// The connection is gone, and it goes on by itself.
  final bool isWaiting;

  /// Why it stopped for good.
  final String? failure;
}

/// Null until this device sends something.
class SlackUploadController extends Notifier<SlackUpload?> {
  UploadCancelToken? _cancel;

  @override
  SlackUpload? build() {
    followSession(ref);
    ref.watch(apiProvider);
    ref.onDispose(stop);
    return null;
  }

  /// Announces [file] and sends it in the background.
  Future<void> begin(SlackFile file) async {
    final import = await ref
        .read(moveServerActionsProvider)
        .beginSlack(file.name, file.size);
    goOn(import, file);
  }

  /// Sends the rest of [file] for a copy that waits for it.
  void goOn(DiscordImport import, SlackFile file) {
    stop();
    final cancel = _cancel = UploadCancelToken();
    unawaited(_send(import, file, cancel));
  }

  /// Ends the sending; what arrived stays on the server.
  void stop() {
    _cancel?.cancel();
    _cancel = null;
  }

  Future<void> _send(
    DiscordImport import,
    SlackFile file,
    UploadCancelToken cancel,
  ) async {
    // Android's copy of the file is not cleared while somebody holds it.
    final holders = ref.read(pickerHoldersProvider)..add(cancel);
    final actions = ref.read(moveServerActionsProvider);
    var sent = import.export?.received ?? 0;
    var isWaiting = false;
    void show({String? failure}) {
      if (cancel.isCancelled) return;
      state = SlackUpload(
        importId: import.id,
        sent: sent,
        isWaiting: isWaiting,
        failure: failure,
      );
    }

    show();
    try {
      await actions.sendSlack(
        import,
        file.source,
        cancel: cancel,
        onProgress: (now) {
          sent = now;
          show();
        },
        onRetrying: (now) {
          isWaiting = now;
          show();
        },
      );
      sent = file.size;
      show();
    } on UploadCancelled catch (error, stack) {
      AppLog.swallowed(LogTag.ui, 'The export is not wanted', error, stack);
    } on Object catch (error, stack) {
      isWaiting = false;
      show(
        failure: reportFailureSentence(
          LogTag.ui,
          'send the export',
          error,
          stack,
        ),
      );
    } finally {
      holders.remove(cancel);
    }
  }
}

final slackUploadProvider =
    NotifierProvider<SlackUploadController, SlackUpload?>(
      SlackUploadController.new,
    );
