// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Keys of end-to-end encrypted calls (docs/call-encryption.md, sections 5 and 6).
///
/// [CallKeySession] decides who gets a key and when keys change; [CallCrypto]
/// makes, checks and opens the bytes. Neither knows of Flutter or of media.
library;

export 'src/call_card.dart'
    show CallCard, CallRole, callKeysVersion, cardIdOf, keySlots;
export 'src/call_crypto.dart' show CallCrypto, CallKeyPair, RefusedBytes;
export 'src/call_key_server.dart' show ApiCallKeyServer;
export 'src/call_key_session.dart' show CallKeySession;
export 'src/call_place.dart'
    show CallFrameKeys, CallKeyEnd, CallKeyServer, CallMember, CallPlace;
export 'src/join_choice.dart' show JoinChoice, chooseJoin, mayOfferCallWithout;
