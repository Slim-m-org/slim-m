// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
library;

import 'dart:async';
import 'client.dart';
import 'client_transport.dart';

/// A bot's button press, menu choice and form submit; its own answers come from its process, never this client.
extension SlimmApiInteractions on SlimmApi {
  /// Presses [customId] on [messageId]. [id] is the caller's own UUID, so a
  /// retry after a timeout is the same press rather than a second one.
  Future<void> pressMessageButton({
    required String channelId,
    required String messageId,
    required String id,
    required String customId,
    List<String>? values,
  }) =>
      send(
        'POST',
        '/channels/$channelId/messages/$messageId/interactions',
        body: {
          'id': id,
          'custom_id': customId,
          if (values != null) 'values': values,
        },
      );

  /// Sends the answers to the form the bot opened for the press
  /// [interactionId]. [id] is the caller's own UUID, so a retry is the same
  /// submission. [choices] are the answers of the fields that are not typed
  /// in; one left out keeps what the bot chose from the start.
  Future<void> submitInteractionForm({
    required String channelId,
    required String interactionId,
    required String id,
    required Map<String, String> fields,
    Map<String, List<String>> choices = const {},
  }) =>
      send(
        'POST',
        '/channels/$channelId/interactions/$interactionId/submit',
        body: {
          'id': id,
          'fields': fields,
          if (choices.isNotEmpty) 'choices': choices,
        },
      );
}
