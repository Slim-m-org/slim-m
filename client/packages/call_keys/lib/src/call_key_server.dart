// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
library;

import 'dart:typed_data';

import 'package:slimm_api/api.dart';

import 'call_place.dart';

/// [CallKeyServer] over the Space's own routes.
class ApiCallKeyServer implements CallKeyServer {
  const ApiCallKeyServer(this._api, this._channelId);

  final SlimmApi _api;
  final String _channelId;

  @override
  Future<CallKeysState> putCard(Uint8List card) =>
      _api.putCallCard(_channelId, card);

  @override
  Future<CallKeysState> readKeys(String cardId) =>
      _api.callKeys(_channelId, cardId);

  @override
  Future<void> sendKeys(String cardId, int number, List<SealedCallKey> keys) =>
      _api.sendCallKeys(_channelId, cardId: cardId, number: number, keys: keys);

  @override
  Future<CallKeysState> wantKeys(String cardId, List<String> fromCards) =>
      _api.wantCallKeys(_channelId, cardId: cardId, fromCards: fromCards);
}
