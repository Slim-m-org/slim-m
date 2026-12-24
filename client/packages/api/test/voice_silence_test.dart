// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A moderator's mute of a member in calls: the frame and the profile fields.
library;

import 'dart:convert';

import 'package:slimm_api/api.dart';
import 'package:test/test.dart';

void main() {
  test('parses a voice.silence frame and ignores one without a member', () {
    final frame = {'type': 'voice.silence', 'muted': true, 'deafened': false};
    final event = ServerEvent.parse(jsonEncode({...frame, 'user_id': 'u1'}));
    expect((event as VoiceSilenceChanged).userId, 'u1');
    expect(ServerEvent.parse(jsonEncode(frame)), isNull);
  });

  test('a profile reads the fields, and an absent one as not muted', () {
    final json = {
      'id': 'u1',
      'username': 'ann',
      'display_name': 'Ann',
      'created_at': 1,
    };
    final plain = UserProfile.fromJson(json);
    final muted = UserProfile.fromJson({...json, 'voice_muted': true});
    expect((plain.voiceMuted, plain.voiceDeafened), (false, false));
    expect((muted.voiceMuted, muted.voiceDeafened), (true, false));
    expect(muted, isNot(plain));
  });
}
