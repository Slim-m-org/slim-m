// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
library;

import 'dart:async';
import 'exceptions.dart';
import 'models.dart';
import 'client.dart';
import 'client_transport.dart';

/// Voice: joining a channel's room, evicting a participant, and previewing
/// who is already in one, the `voice` tag.
extension SlimmApiVoice on SlimmApi {
  /// Mints a join token for a channel's voice room.
  ///
  /// Throws [NotConfiguredException] when the deployment has no SFU, which is
  /// a supported way to run text-only rather than a fault, so a caller should
  /// hide voice rather than retry.
  ///
  /// [automatic] marks a rejoin nobody asked for, which the server refuses with a
  /// [ConflictException.isOnCallElsewhere] when the account's call is elsewhere by now.
  ///
  /// [moved] follows a move somebody made, and [waitedMs] is how long ago the person pressed for a
  /// join that waited for the server; both are refused the same way when the call is over here.
  ///
  /// [encryption] is the highest version of the call key formats this app can do; without it the
  /// server keeps the app out of encrypted calls. [agreesToNormal] says that its person agreed to
  /// a direct or group call that is not encrypted, should one begin now.
  Future<VoiceToken> voiceToken(
    String channelId, {
    bool automatic = false,
    bool moved = false,
    int? waitedMs,
    int? encryption,
    bool agreesToNormal = false,
  }) async {
    final tab = await voiceTab;
    final query = {
      if (tab != null) 'tab': tab,
      if (automatic) 'automatic': 'true',
      if (moved) 'moved': 'true',
      if (waitedMs != null) 'waited_ms': '$waitedMs',
      if (encryption != null) 'encryption': '$encryption',
      if (agreesToNormal) 'not_encrypted': 'true',
    };
    final json = await send(
      'POST',
      '/channels/$channelId/voice/token',
      query: query.isEmpty ? null : query,
    );
    return VoiceToken.fromJson(json as Map<String, dynamic>);
  }

  /// Evicts a participant from a channel's voice room.
  ///
  /// Idempotent: removing somebody who is not connected succeeds, so a retry
  /// after a timeout is safe. This does not bar them from rejoining - taking
  /// away CONNECT is what does that - it makes the removal take effect now
  /// rather than when their current token lapses.
  Future<void> kickVoiceParticipant(String channelId, String userId) => send(
        'POST',
        '/channels/$channelId/voice/participants/$userId/kick',
        expectNoContent: true,
      );

  /// Tells the call whether this client has deafened itself, for the icon
  /// beside their name. The server publishes it; a client cannot set its own
  /// participant attributes.
  Future<void> setVoiceDeafened(String channelId, {required bool deafened}) =>
      send(
        'PUT',
        '/channels/$channelId/voice/deafened',
        body: {'deafened': deafened},
        expectNoContent: true,
      );

  /// Raises or lowers the caller's own hand in the call; the server keeps when it went up.
  Future<void> setHandRaised(String channelId, {required bool raised}) => send(
        'PUT',
        '/channels/$channelId/voice/hand',
        body: {'raised': raised},
        expectNoContent: true,
      );

  /// Lowers [userId]'s hand. Needs the right to mute others.
  Future<void> lowerHand(String channelId, String userId) => send(
        'DELETE',
        '/channels/$channelId/voice/hands/$userId',
        expectNoContent: true,
      );

  /// Lowers every hand in the call. Needs the right to mute others.
  Future<void> lowerAllHands(String channelId) => send(
        'DELETE',
        '/channels/$channelId/voice/hands',
        expectNoContent: true,
      );

  /// Tells everyone watching [channelId] that this client muted or unmuted,
  /// so a roster outside the call shows it; the SFU carries the mute itself.
  Future<void> setVoiceMuted(String channelId, {required bool muted}) => send(
        'PUT',
        '/channels/$channelId/voice/muted',
        body: {'muted': muted},
        expectNoContent: true,
      );

  /// Moves a participant from [channelId]'s call to [toChannelId]'s.
  ///
  /// Needs MOVE_MEMBERS in both channels. The server tells the moved account
  /// over the socket and takes them out of this call; their client joins the
  /// destination itself.
  Future<void> moveVoiceParticipant(
    String channelId,
    String userId,
    String toChannelId,
  ) =>
      send(
        'POST',
        '/channels/$channelId/voice/participants/$userId/move',
        body: {'to_channel_id': toChannelId},
        expectNoContent: true,
      );

  /// Refreshes proof that this client is still on a channel's call.
  ///
  /// Idempotent, and meant to be sent on a plain interval for as long as the
  /// call is connected: a heartbeat that stops arriving is what the server
  /// uses to bound how long a terminated app can leave a ghost participant
  /// behind, rather than waiting on the SFU's own default. Throws
  /// [NotConfiguredException] when the deployment has no SFU.
  Future<void> sendVoiceHeartbeat(String channelId) => send(
        'POST',
        '/channels/$channelId/voice/heartbeat',
        expectNoContent: true,
      );

  /// Tells the server whether this client is speaking in a channel's call, which
  /// the space's AFK timeout counts silence against. A report of `false` only
  /// starts the silence clock, which is how this client says it reports speech.
  Future<void> reportVoiceSpeaking(String channelId,
          {required bool speaking}) =>
      send(
        'POST',
        '/channels/$channelId/voice/speaking',
        body: {'speaking': speaking},
        expectNoContent: true,
      );

  /// Tells the server this client left a channel's call cleanly, so its
  /// heartbeat entry is dropped now rather than left for the server's sweep
  /// to rediscover once it goes stale and call the SFU about a participant
  /// who already disconnected on their own.
  ///
  /// Best-effort by the caller's own convention, same as [sendVoiceHeartbeat]:
  /// if this never lands, the sweep still cleans up in time, just later and
  /// with a wasted RPC on the server's side.
  ///
  /// An app in an encrypted call names its [cardId], so that a goodbye from a
  /// device that was replaced leaves the member's other device in the call.
  ///
  /// [leftMs] is how long ago the person hung up, so a goodbye that was held up ends no call they
  /// joined since.
  Future<void> forgetVoiceHeartbeat(
    String channelId, {
    String? cardId,
    int? leftMs,
  }) =>
      send(
        'DELETE',
        '/channels/$channelId/voice/heartbeat',
        query: {
          if (cardId != null) 'card_id': cardId,
          if (leftMs != null) 'left_ms': '$leftMs',
        },
        expectNoContent: true,
      );

  /// Who is currently in a channel's voice room, whether or not this client
  /// has joined it.
  ///
  /// A real round trip to the server's SFU, unlike [voiceToken], which is pure
  /// local signing; poll this on an interval rather than on every render.
  ///
  /// Throws [NotConfiguredException] when the deployment has no SFU (hide the
  /// roster rather than retry), and [UnavailableException] when one is
  /// configured but could not be reached just now (unknown, not empty; keep
  /// showing the last roster you had rather than clearing it to nothing).
  Future<List<VoiceRosterParticipant>> voiceRoster(String channelId) async =>
      (await voiceRosterSnapshot(channelId)).participants;

  /// [voiceRoster] with the call's age the same response carries.
  Future<VoiceRoster> voiceRosterSnapshot(String channelId) async {
    final tab = await voiceTab;
    final json = await send(
      'GET',
      '/channels/$channelId/voice/roster',
      query: tab == null ? null : {'tab': tab},
    );
    return VoiceRoster.fromJson(json as Map<String, dynamic>);
  }

  /// Who is in every voice channel this account can see, by channel id. A
  /// channel that is missing was not answered for, so ask
  /// [voiceRosterSnapshot] about it.
  ///
  /// Throws [NotFoundException] on a server without the route, and
  /// [NotConfiguredException] as [voiceRoster] does.
  Future<Map<String, VoiceRoster>> voiceRosters() async {
    final tab = await voiceTab;
    final json = await send(
      'GET',
      '/voice/rosters',
      query: tab == null ? null : {'tab': tab},
    );
    final channels =
        (json as Map<String, dynamic>)['channels'] as List<dynamic>;
    return {
      for (final channel in channels.cast<Map<String, dynamic>>())
        channel['channel_id'] as String: VoiceRoster.fromJson(channel),
    };
  }

  /// Rings the other side of a DM channel's call.
  ///
  /// Throws [NotConfiguredException] when the deployment has no SFU, and
  /// [NotFoundException] for anything that is not a DM between this caller
  /// and exactly one other account.
  Future<RingStarted> ringDmCall(String channelId) async {
    final json = await send('POST', '/channels/$channelId/voice/ring');
    return RingStarted.fromJson(json as Map<String, dynamic>);
  }

  /// The rings still waiting on this account, newest first.
  ///
  /// For a client that connected after the `call.ringing` frame was sent, such
  /// as an app launched by a VoIP push; nothing is claimed by reading.
  Future<List<OutstandingDmCallRing>> listIncomingDmCallRings() async {
    final json = await send('GET', '/voice/rings/incoming');
    return ((json as Map<String, dynamic>)['rings'] as List<dynamic>)
        .map((r) => OutstandingDmCallRing.fromJson(r as Map<String, dynamic>))
        .toList();
  }

  /// Declines an incoming DM call ring. Idempotent: declining one that
  /// already ended some other way still succeeds.
  Future<void> declineDmCallRing(String channelId) => send(
        'POST',
        '/channels/$channelId/voice/ring/decline',
        expectNoContent: true,
      );

  CallAudioStatus _callAudioStatus(Object? json) {
    if (json is! Map<String, dynamic>) {
      throw const TransportException('The call audio answer was unreadable.');
    }
    return CallAudioStatus.fromJson(json);
  }

  /// Whether a module is hearing this call, and which modules the caller may
  /// turn on (decision 0105).
  Future<CallAudioStatus> callAudio(String channelId) async {
    final json = await send('GET', '/channels/$channelId/voice/call-audio');
    return _callAudioStatus(json);
  }

  /// Asks everyone in the call to let [moduleId] hear it. The caller's press
  /// is their own yes. 409 when busy, 429 with a wait after a decline.
  Future<CallAudioStatus> requestCallAudio(
    String channelId,
    String moduleId,
  ) async {
    final json = await send(
      'POST',
      '/channels/$channelId/voice/call-audio',
      body: {'module_id': moduleId},
    );
    return _callAudioStatus(json);
  }

  /// Asks everyone in the call to let the server transcribe it (decision 0113).
  Future<CallAudioStatus> requestVoiceTranscript(String channelId) async {
    final json = await send('POST', '/channels/$channelId/voice/transcript');
    return _callAudioStatus(json);
  }

  /// Answers the ask: a no stops it for everyone and never says who.
  Future<CallAudioStatus> answerCallAudio(
    String channelId, {
    required bool allow,
  }) async {
    final json = await send(
      'PUT',
      '/channels/$channelId/voice/call-audio/consent',
      body: {'allow': allow},
    );
    return _callAudioStatus(json);
  }

  /// Stops a module hearing this call, for everyone.
  Future<void> stopCallAudio(String channelId) => send(
        'DELETE',
        '/channels/$channelId/voice/call-audio',
        expectNoContent: true,
      );
}
