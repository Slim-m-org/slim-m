// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
library;

import 'client.dart';
import 'client_transport.dart';
import 'models.dart';

/// Keeping up with a copied Discord server. The owner of the Space begins it
/// and decides on its channels; administrators see, pause and end it.
extension SlimmApiDiscordLink on SlimmApi {
  Future<DiscordLink> _link(Future<Object?> answer) async =>
      DiscordLink.fromJson(await answer as Map<String, dynamic>);

  Future<DiscordLinkStatus> getDiscordLink() async =>
      DiscordLinkStatus.fromJson(
        await send('GET', '/discord-link') as Map<String, dynamic>,
      );

  /// Takes in the bot's [token], which no answer ever shows again; a hosted
  /// Space sends none.
  Future<DiscordLink> beginDiscordLink([String? token]) => _link(
        send(
          'POST',
          '/discord-link',
          body: {if (token != null) 'token': token},
        ),
      );

  /// Ends it for good; every message stays on both sides. While deletes wait it
  /// takes a choice, and without one throws a [ConflictException] with
  /// [ConflictException.needsHeldChoice].
  Future<DiscordLink> stopDiscordLink({DiscordLinkHeld? held}) => _link(
        send(
          'DELETE',
          '/discord-link',
          query: held == null ? null : {'held': held.wire},
        ),
      );

  Future<DiscordLink> renewDiscordLinkCode() =>
      _link(send('POST', '/discord-link/code'));

  Future<DiscordLink> runDiscordLink() =>
      _link(send('POST', '/discord-link/start'));

  Future<DiscordLink> pauseDiscordLink() =>
      _link(send('POST', '/discord-link/pause'));

  /// Decides about deletes that waited because there were suddenly many.
  Future<DiscordLink> decideDiscordLinkDeletes(
    DiscordLinkHeld held, {
    required bool fromDiscord,
  }) =>
      _link(
        send(
          'POST',
          '/discord-link/deletes',
          body: {'from': fromDiscord ? 'discord' : 'space', 'held': held.wire},
        ),
      );

  Future<void> setDiscordLinkChannel(String channelId, DiscordLinkMode mode) =>
      send(
        'PUT',
        '/discord-link/channels/$channelId',
        body: {'mode': mode.wire},
        expectNoContent: true,
      );
}
