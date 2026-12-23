// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A bot changing its message's files: the `message.attachments` frame and a
/// REST page replace what a viewer holds, a bare edit frame keeps it.
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/providers/live_events.dart';
import 'package:slimm_app/src/features/messages/providers/message_extras.dart';

Map<String, Object> _file(String id) => {
  'id': id,
  'filename': '$id.png',
  'content_type': 'image/png',
  'size': 1,
};

api.Message _message([List<String> files = const []]) => api.Message.fromJson({
  'id': 'm1',
  'channel_id': 'c1',
  'author_id': 'bot',
  'author_display_name': 'Bot',
  'seq': 1,
  'content': 'chart',
  'created_at': 1,
  'attachments': files.map(_file).toList(),
});

void main() {
  test('a frame, and a page, replace the files a viewer holds', () async {
    final events = StreamController<api.ServerEvent>.broadcast();
    addTearDown(events.close);
    final container = ProviderContainer(
      overrides: [liveEventsProvider.overrideWithValue(events.stream)],
    );
    addTearDown(container.dispose);
    final extras = container.read(messageExtrasProvider.notifier);
    List<String> held() => [
      for (final file in extras.extrasFor('m1').attachments) file.id,
    ];

    extras.applyMessage(_message(['a', 'b']));
    events.add(
      api.ServerEvent.parse(
        jsonEncode({
          'type': 'message.attachments',
          'channel_id': 'c1',
          'message_id': 'm1',
          'attachments': [_file('b'), _file('c')],
        }),
      )!,
    );
    await Future<void>.delayed(Duration.zero);
    expect(held(), ['b', 'c']);

    extras.applyMessage(_message());
    expect(held(), ['b', 'c'], reason: 'an edit frame carries no files');

    extras.applyMessages([_message()]);
    expect(held(), isEmpty, reason: 'a page tells what the message has now');
  });
}
