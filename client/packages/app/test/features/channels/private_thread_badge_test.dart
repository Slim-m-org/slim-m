// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What a private thread lights: those in it, whom every message there mentions, and nobody who
/// only may look in. The settings of the channel it is under apply.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_api/api.dart' show NotificationPreference;
import 'package:slimm_app/src/features/accounts/providers/account_unread.dart';
import 'package:slimm_app/src/features/channels/providers/channel_notification_overrides_controller.dart';
import 'package:slimm_data/data.dart';

const _mentions = NotificationPreference.mentions;
const _nothing = NotificationPreference.nothing;
const _everything = NotificationPreference.everything;

Channel _thread({int mentionedSeq = 0, String? level}) => Channel(
  id: 't1',
  name: 'ticket',
  kind: 'text',
  createdAt: 0,
  position: 0,
  cursor: 3,
  lastReadSeq: 0,
  mentionedSeq: mentionedSeq,
  slowModeSeconds: 0,
  joinMuted: false,
  isPersonalSpace: false,
  defaultNotification: level,
  categoryId: 'cat-1',
  privateUnder: 'c1',
);

AccountUnread _count(
  Channel channel, [
  Map<String, NotificationPreference> byChannel = const {},
]) => countUnread([
  channel,
], ChannelNotificationOverridesState(byChannel: byChannel));

void main() {
  test('new messages light it for those in it only', () {
    expect(_count(_thread()), AccountUnread.none);
    expect(
      _count(_thread(mentionedSeq: 3)),
      const AccountUnread(channels: 1, mentions: 1),
    );
  });

  test('not even everything lights it for somebody who looks on', () {
    for (final loud in ['c1', 't1']) {
      expect(_count(_thread(), {loud: _everything}), AccountUnread.none);
    }
  });

  test('muting its channel mutes it, unless it has a choice of its own', () {
    final waiting = _thread(mentionedSeq: 3);
    expect(_count(waiting, {'c1': _nothing}), AccountUnread.none);
    expect(_count(waiting, {'c1': _nothing, 't1': _mentions}).mentions, 1);
    const category = ChannelNotificationOverridesState(
      mutedCategories: {'cat-1'},
    );
    expect(countUnread([waiting], category), AccountUnread.none);
    expect(_count(_thread(mentionedSeq: 3, level: 'nothing')).any, isFalse);
  });

  test('its menu names the choice for the channel as what it follows', () {
    const muted = ChannelNotificationOverridesState(
      byChannel: {'c1': _nothing, 't1': _mentions},
    );
    expect(muted.defaultFor(_thread()), _nothing);
    expect(muted.effectiveFor(_thread()), _mentions);
  });
}
