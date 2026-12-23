// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
library;

import 'dart:async';
import 'models.dart';
import 'client.dart';
import 'client_transport.dart';

/// Commands with options, as a member meets them. A bot registers its own from
/// its process. See docs/discord-compat/client-commands.md.
extension SlimmApiAppCommands on SlimmApi {
  /// The commands of all three kinds the caller may use in [channelId].
  Future<List<AppCommand>> listAppCommands(String channelId) async =>
      AppCommand.listFromJson(
        await send('GET', '/channels/$channelId/app-commands'),
      );

  /// Runs [commandId]. [id] is the caller's own UUID, so a retry after a
  /// timeout is the same run; the answer names it. [targetId] is the person or
  /// message a menu command was used on.
  Future<void> runAppCommand({
    required String channelId,
    required String commandId,
    required String id,
    List<AppCommandValue> options = const [],
    String? targetId,
  }) =>
      send(
        'POST',
        '/channels/$channelId/app-commands/$commandId/run',
        body: {
          'id': id,
          'options': [for (final o in options) o.toJson()],
          'rich_forms': true,
          if (targetId != null) 'target_id': targetId,
        },
      );

  /// What the bot suggests for the focused one of [options]; empty when it has
  /// nothing or takes too long.
  Future<List<AppCommandChoice>> suggestAppCommandOption({
    required String channelId,
    required String commandId,
    required List<AppCommandValue> options,
  }) async {
    final json = await send(
      'POST',
      '/channels/$channelId/app-commands/$commandId/suggestions',
      body: {
        'options': [for (final o in options) o.toJson()],
      },
    );
    return ((json as Map<String, dynamic>)['choices'] as List<dynamic>)
        .map((c) => AppCommandChoice.fromJson(c as Map<String, dynamic>))
        .toList(growable: false);
  }
}
