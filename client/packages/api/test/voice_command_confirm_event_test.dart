// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Frame-parsing coverage for `voice.command_confirm`: the people a spoken
/// kick or timeout could mean, private to the account that spoke.
library;

import 'dart:convert';

import 'package:slimm_api/api.dart';
import 'package:test/test.dart';

Map<String, dynamic> frame({
  String action = 'time_out',
  Object? seconds = 300,
  List<Object?>? candidates,
}) =>
    {
      'type': 'voice.command_confirm',
      'channel_id': 'c1',
      'action': action,
      if (seconds != null) 'duration_seconds': seconds,
      'heard': 'aida',
      'candidates': candidates ??
          [
            {
              'user_id': 'u1',
              'display_name': 'Ada',
              'username': 'ada',
              'was': 'Aida',
            },
          ],
      'more': false,
    };

VoiceCommandConfirm? parse(Map<String, dynamic> json) =>
    ServerEvent.parse(jsonEncode(json)) as VoiceCommandConfirm?;

void main() {
  test('a timeout frame carries its length, names and the old name', () {
    final event = parse(frame())!;
    expect(event.action, VoiceCommandAction.timeOut);
    expect(event.duration, const Duration(minutes: 5));
    expect(event.channelId, 'c1');
    expect(event.heard, 'aida');
    expect(event.candidates.single.username, 'ada');
    expect(event.candidates.single.was, 'Aida');
    expect(event.more, isFalse);
  });

  test('an eject frame has no length, and nobody matched is still a frame', () {
    final event = parse(
      frame(action: 'eject', seconds: null, candidates: const []),
    )!;
    expect(event.action, VoiceCommandAction.eject);
    expect(event.duration, isNull);
    expect(event.candidates, isEmpty);
  });

  test('an action this client does not know is dropped', () {
    expect(ServerEvent.parse(jsonEncode(frame(action: 'ban'))), isNull);
  });

  test('a missing field or a bad candidate drops the frame', () {
    expect(ServerEvent.parse(jsonEncode(frame(seconds: null))), isNull);
    expect(
      ServerEvent.parse(jsonEncode(frame(candidates: [
        {'user_id': 'u1'}
      ]))),
      isNull,
    );
    final noHeard = frame()..remove('heard');
    expect(ServerEvent.parse(jsonEncode(noHeard)), isNull);
  });
}
