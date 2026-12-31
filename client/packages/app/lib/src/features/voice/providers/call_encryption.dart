// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Decides before each call whether it is encrypted, and runs the keys of the one that is.
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart';
import 'package:slimm_call_keys/call_keys.dart';
import 'package:slimm_rtc/rtc.dart' show CallSeal;

import '../../../providers/live_events.dart';
import '../../../providers/providers.dart';
import '../../../providers/session_scope.dart';
import '../../../sync/providers/sync_status.dart';
import '../../auth/providers/server_identity_proof.dart' show identityHandleFor;
import 'call_conversation.dart';
import 'call_encryption_state.dart';
import 'call_readmission.dart';
import 'call_refusal.dart';
import 'encrypted_before.dart';
import 'sealed_call.dart';

/// The platforms whose calls passed the frame check (docs/call-encryption.md, section 12).
/// Every other app tells the server nothing and is kept out of encrypted calls.
const _checkedPlatforms = {TargetPlatform.linux, TargetPlatform.android};

/// The highest version of the key formats this app can do; null where it cannot encrypt.
final callEncryptionVersionProvider = Provider<int?>(
  (_) => !kIsWeb && _checkedPlatforms.contains(defaultTargetPlatform)
      ? callKeysVersion
      : null,
);

final callCryptoProvider = FutureProvider<CallCrypto>((_) => CallCrypto.load());

/// Makes the media side of an encrypted call; a test puts one in without WebRTC.
final callSealProvider = Provider<CallSeal Function()>((_) => CallSeal.new);

/// A call this app does not join, with the sentence to show.
class CallNotJoined implements Exception {
  const CallNotJoined(this.message);

  final String message;

  @override
  String toString() => message;
}

/// What the running call does when its encryption ends it.
class CallEncryptionHost {
  const CallEncryptionHost({
    required this.end,
    required this.joinAgain,
    required this.movedAway,
  });

  /// Leaves the call and shows [message] in its place.
  final Future<void> Function(String channelId, String message) end;
  final Future<void> Function(String channelId) joinAgain;

  /// The account is in this call on another device now.
  final void Function(String channelId) movedAway;
}

class CallEncryptionController extends Notifier<CallEncryptionState> {
  static const _notEncrypted = 'This call is not encrypted.';
  static const _refused =
      'The Space did not let this app take part in the call.';
  static const _broken =
      'This call ended because the app could not encrypt it.';

  /// Set by the call's own controller before its first join.
  CallEncryptionHost? host;

  /// Set by the running heartbeat: sends one now instead of at the next tick.
  void Function()? beatNow;

  SealedCall? _call;
  CallReadmission? _readmission;
  CallConversation? _conversation;

  /// Which join or call is the newest: one that waited checks that it still is.
  int _turn = 0;

  late var _before = _noteOnDevice();
  EncryptedBefore _noteOnDevice() =>
      EncryptedBefore(() => ref.read(preferencesProvider.future));

  /// Channels an encrypted call was moved to: the next one there must be encrypted or agreed to.
  final _movedTo = <String>{};
  String? _agreedTo;

  /// The normal call the person last said yes to, which a lost connection brings back unasked.
  ({String channelId, String? callId})? _agreedCall;
  final _cards = <String, String>{};
  String? _secondTryIn;

  @override
  CallEncryptionState build() {
    ref.onDispose(_drop);
    onSessionChange(ref, _forgetPerson);
    return const CallEncryptionState();
  }

  /// What one person said yes to counts for nobody else. A call that runs ends with its media.
  void _forgetPerson() {
    _agreedTo = null;
    _agreedCall = null;
    _secondTryIn = null;
    _movedTo.clear();
    // Read from the device again, where a sign-out may have removed it.
    _before = _noteOnDevice();
    if (_call != null) return;
    _drop();
    state = const CallEncryptionState();
  }

  /// What to tell the server when asking to join; null leaves the request as it was.
  int? get version => ref.read(callEncryptionVersionProvider);

  /// The person said yes to a call that is not encrypted, for the next join of [channelId].
  void agreeTo(String channelId) => _agreedTo = channelId;

  /// Whether the join that begins now was agreed to. A yes is for one join, also when that one fails.
  bool takeAgreement(String channelId) {
    final agreed = _agreedTo == channelId;
    _agreedTo = null;
    return agreed;
  }

  /// A moderator moves the call: what is encrypted here must be encrypted there.
  void movesTo(String channelId) {
    if (_call != null) _movedTo.add(channelId);
  }

  /// This app's card in [channelId]'s call, which its heartbeat and goodbye name.
  String? cardIn(String channelId) => _cards[channelId];

  void onPulse(String channelId, CallPulse? pulse) {
    final call = _call;
    if (pulse == null || call?.place.channelId != channelId) return;
    if (pulse.isKnown) _readmission?.onKnown();
    call!.onPulse(pulse);
  }

  /// Who to tell when the server says that [card] is not in the call; null unless that call runs.
  CallReadmission? readmissionOf(String card) =>
      _call?.keys.cardId == card ? _readmission : null;

  /// Asks for the token that puts [call] back in; a call that is another by now is joined anew.
  Future<void> _askToBeIn(SealedCall call) async {
    final token = await ref
        .read(apiProvider)
        .voiceToken(call.place.channelId, automatic: true, encryption: version);
    if (!identical(call, _call)) return;
    final now = token.call;
    if (now == null ||
        !now.mode.isEncrypted ||
        now.callId != call.place.callId) {
      _ended(call, CallKeyEnd.callOver);
    }
  }

  /// Whether the call [token] is for may have anything to do with encryption.
  bool concerns(String channelId, VoiceToken token) =>
      version != null || token.call != null;

  /// What to seal the call in [channelId] with, null for a normal one.
  ///
  /// Throws [CallNotJoined] when it must not be joined as it is, or cannot be encrypted.
  /// [hasAgreed] is what [takeAgreement] said as this join began.
  /// [isRejoin] says that the app itself brings back a call whose connection was lost.
  Future<CallSeal?> prepare(
    String channelId,
    VoiceToken token, {
    bool hasAgreed = false,
    bool isRejoin = false,
  }) async {
    _drop();
    _cards.remove(channelId);
    final mode = token.call?.mode;
    final asked = (channelId: channelId, callId: token.call?.callId);
    final agreed = hasAgreed || isRejoin && _agreedCall == asked;
    _agreedCall = agreed ? asked : null;
    final turn = _turn;
    final before = await _before.of(_me);
    _checkNewest(turn);
    if (mode == null && before.isEmpty && !_movedTo.contains(channelId)) {
      state = const CallEncryptionState();
      return null;
    }
    final conversation = _conversation = CallConversation(
      ref.container,
      channelId,
      me: _me,
    );
    final isKnown = await conversation.isKnown(
      mustWait: mode?.isEncrypted ?? false,
    );
    _checkNewest(turn);
    // A channel this app knows nothing of is taken for the place it would have to ask about.
    final choice = chooseJoin(
      mode: mode,
      isDirectOrGroup: conversation.members != null || !isKnown,
      mustBeEncrypted: _movedTo.contains(channelId),
      wasEncrypted:
          before.contains(channelId.toLowerCase()) ||
          before.contains(conversation.direct) ||
          !isKnown && before.isNotEmpty,
    );
    if (choice != JoinChoice.encrypted) {
      _drop();
      return _normal(channelId, mode, choice, agreed: agreed);
    }
    if (version == null) {
      _refuse(
        channelId,
        'This call is encrypted. This app cannot join it yet.',
      );
    }
    if (!isKnown) {
      _refuse(channelId, 'This app does not know the conversation yet.');
    }
    return _seal(channelId, token.call!.callId, conversation, turn);
  }

  void _checkNewest(int turn) {
    if (turn == _turn) return;
    throw const CallNotJoined('A newer call replaced this one.');
  }

  /// A normal call, unless its person has to say yes first.
  CallSeal? _normal(
    String channelId,
    CallMode? mode,
    JoinChoice choice, {
    required bool agreed,
  }) {
    final mustAsk = choice == JoinChoice.askFirst && !agreed;
    state = CallEncryptionState(
      phase: mustAsk ? CallEncryptionPhase.askFirst : CallEncryptionPhase.off,
      channelId: channelId,
      normalBecause: mode?.normalBecause,
    );
    if (mustAsk) throw const CallNotJoined(_notEncrypted);
    _movedTo.remove(channelId);
    return null;
  }

  Future<CallSeal> _seal(
    String channelId,
    String callId,
    CallConversation conversation,
    int turn,
  ) async {
    final CallCrypto crypto;
    final Uint8List? serverKey;
    try {
      crypto = await ref.read(callCryptoProvider.future);
      serverKey = await _pinnedServerKey();
    } on Object catch (error, stack) {
      reportFailure(LogTag.voice, 'start call encryption', error, stack);
      _refuse(channelId, 'This app could not encrypt the call.');
    }
    if (serverKey == null) {
      _refuse(
        channelId,
        "This app has not checked this Space's identity, so it cannot encrypt calls here.",
      );
    }
    _checkNewest(turn);
    final isSecondTry = _secondTryIn == channelId;
    _secondTryIn = null;
    final members = conversation.members;
    final place = members == null
        ? CallPlace.channel(
            callId: callId,
            channelId: channelId,
            userId: _me,
            serverKey: serverKey,
            isSecondTry: isSecondTry,
          )
        : CallPlace.conversation(
            callId: callId,
            channelId: channelId,
            userId: _me,
            serverKey: serverKey,
            mayBeHere: (id) => conversation.members?.contains(id) ?? false,
            isSecondTry: isSecondTry,
          );
    late final SealedCall call;
    final readmission = _readmission = CallReadmission(
      ask: () => _askToBeIn(call),
      onBack: () {
        if (identical(call, _call)) beatNow?.call();
      },
      onRefused: () => _ended(call, CallKeyEnd.refused),
    );
    call = SealedCall(
      crypto: crypto,
      server: ReadmittedKeyServer(
        ApiCallKeyServer(ref.read(apiProvider), channelId),
        readmission,
      ),
      place: place,
      seal: ref.read(callSealProvider)(),
      host: SealedCallHost(
        onEnd: (end) => _ended(call, end),
        onBroken: (_) => _end(call, _broken),
        onChange: () => _show(call),
        onClosed: () => _closed(call),
      ),
    );
    _call = call;
    _cards[channelId] = call.keys.cardId;
    _movedTo.remove(channelId);
    unawaited(_before.note(_me, channelId));
    conversation.onChange = call.keys.membersChanged;
    _listen();
    call.start();
    _show(call);
    return call.seal;
  }

  String get _me => ref.read(sessionProvider).tokens?.userId ?? '';

  /// The key of decision 0112, which vouches for every card.
  Future<Uint8List?> _pinnedServerKey() async {
    final pinned = await ref
        .read(keyStoreProvider)
        .read(identityHandleFor(ref.read(apiProvider).baseUrl));
    if (pinned == null) return null;
    final key = base64.decode(pinned);
    return key.length == 32 ? key : null;
  }

  Never _refuse(String channelId, String reason) {
    _drop();
    state = CallEncryptionState(
      phase: CallEncryptionPhase.notPossible,
      channelId: channelId,
      reason: reason,
    );
    throw CallNotJoined(reason);
  }

  StreamSubscription<ServerEvent>? _events;
  ProviderSubscription<int>? _resyncs;

  void _listen() {
    _events ??= ref.read(liveEventsProvider).listen((event) {
      if (event is! CallKeysChanged) return;
      if (event.channelId != _call?.place.channelId) return;
      _call?.onNews(event.callId, event.news);
    });
    _resyncs ??= ref.container.listen(
      syncResyncProvider,
      (_, _) => _call?.keys.catchUp(),
    );
  }

  /// The media of [seal]'s call is connected, [until] it is not.
  void connected(CallSeal seal, {required Future<Object?> until}) {
    final call = _call;
    if (call == null || !identical(call.seal, seal)) return;
    call.isConnected = true;
    _show(call);
    unawaited(until.then((_) => abandon(seal)));
  }

  /// The join [seal] was made for did not happen, or its call was lost.
  void abandon(CallSeal seal) {
    final call = _call;
    if (call != null && identical(call.seal, seal)) _closed(call);
  }

  void _closed(SealedCall call) {
    if (!identical(call, _call)) return;
    _drop();
    state = const CallEncryptionState();
  }

  void _show(SealedCall call) {
    if (!identical(call, _call)) return;
    state = call.state;
    final other = _conversation?.direct;
    if (other != null && call.hears(other)) {
      unawaited(_before.note(_me, other));
    }
  }

  void _drop() {
    _turn++;
    _call?.dispose();
    _call = null;
    _readmission = null;
    _conversation?.close();
    _conversation = null;
    unawaited(_events?.cancel());
    _events = null;
    _resyncs?.close();
    _resyncs = null;
  }

  void _ended(SealedCall call, CallKeyEnd end) {
    if (!identical(call, _call)) return;
    final channelId = call.place.channelId;
    switch (end) {
      case CallKeyEnd.replaced:
        host?.movedAway(channelId);
        _end(call, 'You joined on another device.');
      case CallKeyEnd.full:
        _end(call, callFullMessage ?? _refused);
      case CallKeyEnd.refused:
        _end(call, _refused);
      case CallKeyEnd.nobodyHeard:
        _secondTryIn = channelId;
        unawaited(host?.joinAgain(channelId));
      case CallKeyEnd.callOver:
        unawaited(host?.joinAgain(channelId));
    }
  }

  void _end(SealedCall call, String reason) {
    if (!identical(call, _call)) return;
    final channelId = call.place.channelId;
    _drop();
    state = CallEncryptionState(
      phase: CallEncryptionPhase.notPossible,
      channelId: channelId,
      reason: reason,
    );
    unawaited(host?.end(channelId, reason));
  }
}

final callEncryptionProvider =
    NotifierProvider<CallEncryptionController, CallEncryptionState>(
      CallEncryptionController.new,
    );
