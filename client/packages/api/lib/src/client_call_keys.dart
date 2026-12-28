// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
library;

import 'dart:convert';
import 'dart:typed_data';

import 'client.dart';
import 'client_transport.dart';
import 'exceptions.dart';
import 'models.dart';

/// The `code` of a [ConflictException] about an encrypted call; mirrors the
/// server's `http/voice/voice_encryption.rs` and `voice_keys.rs`.
abstract final class CallRefusal {
  /// This app cannot take part in the running call.
  static const isEncrypted = 'call_is_encrypted';
  static const botsKeptOut = 'bots_kept_out';
  static const isFull = 'encrypted_call_full';

  /// No such call runs any more; join again for the next one.
  static const isOver = 'call_is_over';
  static const cardUnknown = 'card_unknown';

  /// The account is in this call on another device by now.
  static const cardReplaced = 'card_replaced';
  static const keyIsOld = 'key_is_old';

  /// The server has not seen this app in the call yet, as after its restart; carried by a
  /// [ForbiddenException] and over with the next heartbeat.
  static const notInCall = 'not_in_call';
}

/// Cards and sealed keys of an encrypted call, and the Space's setting
/// (decision 0171, docs/call-encryption.md). The server cannot open the keys.
extension SlimmApiCallKeys on SlimmApi {
  /// What the call in [channelId] is, or the next one would be. Throws
  /// [NotConfiguredException] when the server has no encrypted calls.
  Future<CallEncryption> callEncryption(String channelId) async {
    final json = await send('GET', '/channels/$channelId/voice/encryption');
    return CallEncryption.fromJson(json as Map<String, dynamic>);
  }

  /// Brings this app's [card]; answers with everybody's, its own vouch included.
  Future<CallKeysState> putCallCard(String channelId, Uint8List card) async {
    final json = await send(
      'PUT',
      '/channels/$channelId/voice/card',
      body: {'card': base64.encode(card)},
    );
    return CallKeysState.fromJson(json as Map<String, dynamic>);
  }

  /// Passes on key [number] of [cardId], this app's card, sealed for up to 50 cards.
  Future<void> sendCallKeys(
    String channelId, {
    required String cardId,
    required int number,
    required List<SealedCallKey> keys,
  }) =>
      send(
        'POST',
        '/channels/$channelId/voice/keys',
        body: {
          'card_id': cardId,
          'number': number,
          'keys': [
            for (final key in keys)
              {'to_card': key.cardId, 'sealed': base64.encode(key.sealed)},
          ],
        },
        expectNoContent: true,
      );

  /// The cards in the call and the kept keys for [cardId], this app's card.
  Future<CallKeysState> callKeys(String channelId, String cardId) async {
    final json = await send(
      'GET',
      '/channels/$channelId/voice/keys',
      query: {'card_id': cardId},
    );
    return CallKeysState.fromJson(json as Map<String, dynamic>);
  }

  /// What the server kept for [cardId]; the owners of [fromCards] whose key it
  /// does not have are asked to send it again.
  Future<CallKeysState> wantCallKeys(
    String channelId, {
    required String cardId,
    required List<String> fromCards,
  }) async {
    final json = await send(
      'POST',
      '/channels/$channelId/voice/keys/wanted',
      body: {'card_id': cardId, 'from_cards': fromCards},
    );
    return CallKeysState.fromJson(json as Map<String, dynamic>);
  }

  /// [SlimmApiVoice.sendVoiceHeartbeat] for an app in an encrypted call.
  Future<CallPulse?> sendCallHeartbeat(String channelId, String cardId) async {
    final json = await send(
      'POST',
      '/channels/$channelId/voice/heartbeat',
      query: {'card_id': cardId},
    );
    return CallPulse.tryParse(json);
  }

  /// Whether the Space allows encrypted calls. Requires MANAGE_SERVER.
  Future<SpaceEncryptedCalls> spaceEncryptedCalls() async {
    final json = await send('GET', '/space/encrypted-calls');
    return SpaceEncryptedCalls.fromJson(json as Map<String, dynamic>);
  }

  /// Allows or forbids encrypted calls, from the next call on.
  Future<SpaceEncryptedCalls> setSpaceEncryptedCalls({
    required bool allowed,
  }) async {
    final json = await send(
      'PATCH',
      '/space/encrypted-calls',
      body: {'allowed': allowed},
    );
    return SpaceEncryptedCalls.fromJson(json as Map<String, dynamic>);
  }
}
