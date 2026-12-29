// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Files that arrive together are told about in one notice, a trial account's
/// limit is named as its own, and a channel without the right takes none.
library;

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/channels/providers/channel_permissions.dart';
import 'package:slimm_app/src/features/composer/providers/composer_attachment_drop.dart';
import 'package:slimm_app/src/features/composer/widgets/attachment_limit.dart';
import 'package:slimm_app/src/features/composer/widgets/attachment_intake.dart';
import 'package:slimm_app/src/features/composer/widgets/composer_attachment_server.dart';
import 'package:slimm_app/src/features/composer/widgets/composer_attachments.dart';
import 'package:slimm_app/src/features/share/providers/incoming_share.dart';
import 'package:slimm_app/src/features/share/widgets/channel_share_handoff.dart';
import 'package:slimm_app/src/permissions.dart';
import 'package:slimm_app/src/providers/effective_me.dart';
import 'package:slimm_app/src/providers/server_info.dart';

Future<api.Attachment> _store(
  AttachmentBody _,
  String filename,
  UploadReport _,
) async =>
    api.Attachment(id: filename, filename: filename, contentType: 'x', size: 1);

class _Me extends EffectiveMe {
  _Me(this.trial);

  final bool trial;

  @override
  api.Me? build() => api.Me(
    id: 'u',
    username: 'u',
    displayName: 'U',
    createdAt: 0,
    permissions: 0,
    trial: trial,
  );
}

void main() {
  AttachmentStagingController staging({String? Function()? held}) {
    final controller = AttachmentStagingController(
      held: held,
      maxBytes: () async => (bytes: 100, trial: true),
      upload: _store,
    );
    addTearDown(controller.dispose);
    return controller;
  }

  test('everything wrong with a share is told in one notice', () async {
    final dir = Directory.systemTemp.createTempSync('slimm-share');
    addTearDown(() => dir.deleteSync(recursive: true));
    File('${dir.path}/big.bin').writeAsBytesSync(Uint8List(200));
    File('${dir.path}/ok.bin').writeAsBytesSync(Uint8List(2));
    final into = staging();
    await stageShare(
      ComposerAttachmentDropTarget(staging: into, setError: (_) {}),
      IncomingShare(
        tooLarge: 1,
        files: [
          SharedFile(path: '${dir.path}/big.bin', name: 'big.bin', length: 200),
          SharedFile(path: '${dir.path}/gone', name: 'gone.pdf', length: 4),
          SharedFile(path: '${dir.path}/ok.bin', name: 'ok.bin', length: 2),
        ],
      ),
    );
    expect(into.items.map((a) => a.filename), ['ok.bin']);
    expect(into.refusal, contains(tooLargeNotice(1)));
    expect(
      into.refusal,
      contains("big.bin is 200 B, over your trial account's limit of 100 B"),
    );
    expect(into.refusal, contains('Could not read gone.pdf.'));
  });

  test('one reason for several files is said once', () async {
    final into = staging(held: () => noFilesHereNotice);
    await stageShare(
      ComposerAttachmentDropTarget(staging: into, setError: (_) {}),
      const IncomingShare(
        files: [
          SharedFile(path: '/a', name: 'a', length: 1),
          SharedFile(path: '/b', name: 'b', length: 1),
        ],
      ),
    );
    expect(into.items, isEmpty);
    expect(into.refusal, noFilesHereNotice);
  });

  FileSource file(String name, int length) => FileSource(
    name: name,
    length: () async => length,
    readAll: () async => Uint8List(length),
    openRead: () => Stream.value(Uint8List(length)),
  );

  test('several files over the limit are told in one sentence', () async {
    final into = staging();
    await stageAll(into, [
      for (final name in ['a', 'b', 'c', 'd']) file(name, 200),
      file('ok', 2),
    ]);
    expect(into.items.map((a) => a.filename), ['ok']);
    expect(
      into.refusal,
      "a, b and 2 more are over your trial account's limit of 100 B per file.",
    );
  });

  test('a queued send is held for a file then found too big', () async {
    final asked = Completer<AttachmentLimit?>();
    final into = AttachmentStagingController(
      maxBytes: () => asked.future,
      upload: _store,
    );
    addTearDown(into.dispose);
    final sent = <List<String>>[];
    unawaited(into.stage(Uint8List(200), 'big.png'));
    into.queueSend((staged) async => sent.add(staged.ids));
    asked.complete((bytes: 100, trial: false));
    await pumpEventQueue();
    expect(sent, isEmpty);
    expect(into.failedCount, 1);
    into.remove(into.items.single.localId);
    await pumpEventQueue();
    expect(sent, [<String>[]]);
  });

  test('a queued send carries a picture once its limit is known', () async {
    final asked = Completer<AttachmentLimit?>();
    final into = AttachmentStagingController(
      maxBytes: () => asked.future,
      upload: _store,
    );
    addTearDown(into.dispose);
    final sent = <List<String>>[];
    unawaited(into.stage(Uint8List(20), 'pasted.png'));
    into.queueSend((staged) async => sent.add(staged.ids));
    asked.complete(null);
    await pumpEventQueue();
    expect(sent, [
      ['pasted.png'],
    ]);
  });

  Future<AttachmentLimit?> limit({required bool trial, required int server}) {
    final container = ProviderContainer(
      overrides: [
        effectiveMeProvider.overrideWith(() => _Me(trial)),
        serverInfoProvider.overrideWith(
          (ref) async => api.Version(
            name: 's',
            version: '1',
            protocol: 1,
            maxAttachmentBytes: server,
          ),
        ),
      ],
    );
    addTearDown(container.dispose);
    return container.read(attachmentLimitProvider)();
  }

  test('a trial account gets the lower of the two limits', () async {
    const trialMax = api.InputLimits.trialAttachmentBytes;
    expect(await limit(trial: false, server: 1 << 30), (
      bytes: 1 << 30,
      trial: false,
    ));
    expect(await limit(trial: true, server: 1 << 30), (
      bytes: trialMax,
      trial: true,
    ));
    expect(await limit(trial: true, server: 1024), (bytes: 1024, trial: false));
  });

  const writes = Perm.viewChannel | Perm.sendMessages;
  Future<(bool, bool)> rights(int? bits) async {
    final container = ProviderContainer(
      overrides: [
        channelPermissionsProvider('c1').overrideWith(
          (ref) async => bits ?? (throw const api.TransportException('down')),
        ),
      ],
    );
    addTearDown(container.dispose);
    container.listen(mayAttachProvider('c1'), (_, _) {});
    await pumpEventQueue();
    return (
      container.read(mayAttachProvider('c1')),
      container.read(mayReactProvider('c1')),
    );
  }

  test('only a known no takes files and reactions away', () async {
    expect(await rights(writes), (false, false));
    expect(await rights(writes | Perm.attachFiles), (true, false));
    expect(await rights(writes | Perm.addReactions), (false, true));
    expect(await rights(Perm.viewChannel | Perm.attachFiles), (false, false));
    expect(await rights(null), (true, true));
  });
}
