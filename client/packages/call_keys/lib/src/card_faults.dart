// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
library;

import 'package:slimm_api/api.dart';

import 'call_card.dart';
import 'call_crypto.dart';
import 'call_place.dart';

/// Why [person] gets no key in the call at [place], or null when every check holds.
String? faultOf(CallPerson person, CallPlace place, CallCrypto crypto) {
  final CallCard card;
  try {
    card = crypto.checkCard(
      person.card,
      vouch: person.vouch,
      pinnedServer: place.serverKey,
      call: uuidBytes(place.callId),
      channel: uuidBytes(place.channelId),
    );
  } on RefusedBytes catch (refused) {
    return refused.reason;
  }
  // Compared as text: one member written in two ways would be two people in the list.
  if (person.userId != uuidText(card.subject)) return 'subject';
  if (card.role != CallRole.person.wire) return 'role';
  if (hexOf(cardIdOf(person.card)) != person.cardId) return 'card id';
  if (!(place.mayBeHere?.call(person.userId) ?? true)) return 'stranger';
  return null;
}
