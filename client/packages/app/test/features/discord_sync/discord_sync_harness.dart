// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A made-up Space with a copied Discord server that can keep up with it.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_app/src/features/channels/providers/linkable_channels.dart';
import 'package:slimm_app/src/permissions.dart';
import 'package:slimm_app/src/providers/admin_providers.dart';

import '../move_server/move_server_harness.dart';

/// A link as the server sends it; [more] replaces fields.
Map<String, dynamic> linkJson(
  String state, [
  Map<String, dynamic> more = const {},
]) => {
  'state': state,
  'bot_name': 'Mover',
  'guild_name': 'Harbour',
  'space': 'https://space.example',
  'space_confirmed': true,
  'live': true,
  'channels': [
    {'channel_id': 'c1', 'mode': 'replies'},
    {'channel_id': 'c2', 'mode': 'replies'},
    {'channel_id': 'c3', 'mode': 'in'},
    {'channel_id': 'gone', 'mode': 'off'},
  ],
  ...more,
};

/// The answer to `GET /discord-link`.
Map<String, dynamic> syncJson(
  Map<String, dynamic>? link, {
  bool hosted = false,
}) => {'can_reply': true, if (hosted) 'is_hosted': true, 'link': link};

/// A finished copy of a Discord server, and [link] beside it.
void Function(MoveWorld world) withLink(
  Map<String, dynamic>? link, {
  bool hosted = false,
}) => (world) {
  world
    ..import = importJson('done', {'finished_at': 2})
    ..copied = copiedJson()
    ..sync = syncJson(link, hosted: hosted);
};

final channelNames = linkableChannelsProvider.overrideWith(
  (ref) => [
    for (final (id, name) in [
      ('c1', 'general'),
      ('c2', 'help-and-questions'),
      ('c3', 'announcements'),
    ])
      (id: id, name: name, kind: 'text', restricted: false, categoryId: null),
  ],
);

/// Somebody who does not own the Space but administers it.
final List<Override> asAdministrator = [
  channelNames,
  myPermissionsProvider.overrideWithValue(Perm.administrator),
];
