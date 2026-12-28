// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Who belongs to a private or group conversation, as this app itself knows it.
library;

import 'dart:async';

import 'package:flutter/foundation.dart' show setEquals;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_data/data.dart' show Channel;

import '../../channels/providers/channel_by_id_provider.dart';

/// The members of the conversation in [channel] besides [me]; null when it is a voice channel.
Set<String>? conversationMembers(Channel channel, String me) {
  if (channel.kind != 'dm') return null;
  return {
    ?channel.dmParticipantId?.toLowerCase(),
    for (final id in (channel.dmMemberIds ?? '').split(','))
      if (id.isNotEmpty) id.toLowerCase(),
  }..remove(me.toLowerCase());
}

/// Follows one channel's row for as long as a call there runs.
class CallConversation {
  CallConversation(this._container, String channelId, {required this.me}) {
    _row = _container.listen(channelByIdProvider(channelId), (_, next) {
      final channel = next.valueOrNull;
      if (channel == null) return;
      final before = members;
      members = conversationMembers(channel, me);
      if (!_known.isCompleted) return _known.complete();
      if (!setEquals(before, members)) onChange?.call();
    }, fireImmediately: true);
  }

  /// How long a join waits for the row; the store answers in milliseconds.
  static const patience = Duration(seconds: 5);

  final ProviderContainer _container;
  final String me;
  final _known = Completer<void>();
  late final ProviderSubscription<AsyncValue<Channel?>> _row;

  /// Null in a voice channel, where the server decides who may come.
  Set<String>? members;
  void Function()? onChange;

  /// Whether this app knows the channel.
  Future<bool> isKnown() async {
    try {
      await _known.future.timeout(patience);
      return true;
    } on TimeoutException {
      return false;
    }
  }

  void close() => _row.close();
}
