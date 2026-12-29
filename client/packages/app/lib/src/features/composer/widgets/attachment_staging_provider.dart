// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Where a staging of files comes from: one per channel for its composer, and
/// one made on request for anything else that collects files.
library;

import 'dart:ui' show PlatformDispatcher;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;

import '../../../providers/providers.dart';
import '../../channels/providers/channel_permissions.dart';
import '../../settings/providers/display_preferences.dart';
import '../providers/composer_actions.dart';
import '../providers/new_account.dart';
import '../providers/upload_activity.dart';
import 'composer_attachment_server.dart';
import 'composer_attachments.dart';
import 'picker_temp_files.dart';

/// The staging for one channel, alive for the whole session like the text
/// drafts in `channel_drafts.dart`: a picked file is back on the composer
/// when its channel is reopened, whether the screen switched channels or was
/// torn down for voice, a call or the canvas. In memory only - the bytes are
/// for the tile's preview and the server sweeps an unsent upload after a day,
/// so a restart starts clean. A different account signing in on this process
/// empties every channel's staging, the same boundary the drafts keep.
final attachmentStagingProvider =
    Provider.family<AttachmentStagingController, String>((ref, channelId) {
      final controller = ref.read(attachmentStagingFactoryProvider)(channelId);
      final session = ref.read(sessionProvider);
      final account = session.tokens?.userId;
      final sub = session.changes.listen((tokens) {
        if (tokens?.userId != account) ref.invalidateSelf();
      });
      ref.onDispose(() {
        sub.cancel();
        controller.dispose();
      });
      return controller;
    });

typedef AttachmentStagingFactory =
    AttachmentStagingController Function(
      String channelId, {
      int limit,
      String holder,
      bool Function(api.Attachment file)? swapsFor,
    });

bool _use24Hour(Ref ref) => switch (ref.read(timeFormatControllerProvider)) {
  TimeFormatPreference.h24 => true,
  TimeFormatPreference.h12 => false,
  TimeFormatPreference.system =>
    PlatformDispatcher.instance.alwaysUse24HourFormat,
};

/// Makes a staging whose files upload to the server for a channel. Whoever
/// asks for one disposes it.
final attachmentStagingFactoryProvider = Provider<AttachmentStagingFactory>(
  (ref) =>
      (
        channelId, {
        limit = kMaxStagedAttachments,
        holder = 'one message holds',
        swapsFor,
      }) => AttachmentStagingController(
        swapsFor: swapsFor,
        held: () {
          final until = ref.read(newAccountUntilProvider);
          if (until != null) {
            return newAccountFileSentence(until, use24Hour: _use24Hour(ref));
          }
          return ref.read(mayAttachProvider(channelId))
              ? null
              : noFilesHereNotice;
        },
        limit: limit,
        holder: holder,
        holdKeepAlive: () => ref.read(uploadActivityProvider.notifier).hold(),
        upload: (body, filename, report) async {
          final client = ref.read(composerActionsProvider);
          final capabilities = await serverUploadCapabilities(ref, body.length);
          return ref
              .read(uploadActivityProvider.notifier)
              .track(
                report.resumeKey,
                channelId: channelId,
                total: body.length,
                upload: (tracked) => client.uploadAttachmentAuto(
                  body.source,
                  length: body.length,
                  capabilities: capabilities,
                  filename: filename,
                  channelId: channelId,
                  onProgress: report.call,
                  onSending: (sending) {
                    report.onSending(sending);
                    tracked(sending);
                  },
                  onQueued: report.onQueued,
                  onRetrying: report.onRetrying,
                  resumeKey: report.resumeKey,
                  cancel: body.cancel,
                ),
              );
        },
        onAbandon: (key) =>
            ref.read(composerActionsProvider).abandonUpload(key),
        tempFiles: ref.read(pickerTempFilesProvider),
        maxBytes: ref.read(attachmentLimitProvider),
        onFailure: (_, error) => api.AppLog.warning(
          api.LogTag.media,
          'Could not upload a file',
          error: error,
        ),
      ),
);
