// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What becomes of the Discord rights slim-m does not tell apart, in words.
library;

import '../../../permissions.dart';

/// What each such right comes with here, by the server's name for it.
const _comesWith = {
  'embed links': Perm.sendMessages,
  'use external emoji': Perm.sendMessages,
  'use external stickers': Perm.sendMessages,
  'use application commands': Perm.sendMessages,
  'create public threads': Perm.sendMessages,
  'send in threads': Perm.sendMessages,
  'send voice messages': Perm.sendMessages,
  'send polls': Perm.sendMessages,
  'pin messages': Perm.manageMessages,
  'manage threads': Perm.manageChannels,
  'bypass slow mode': Perm.manageChannels,
  'mute members': Perm.kickMembers,
  'deafen members': Perm.kickMembers,
  'manage nicknames': Perm.kickMembers,
  'time out members': Perm.kickMembers,
  'use voice activity': Perm.connect,
  'video and screen share': Perm.speak,
  'use external sounds': Perm.useSoundboard,
  'view server insights': Perm.manageServer,
  'manage webhooks': Perm.manageServer,
  'manage expressions': Perm.manageServer,
  'create expressions': Perm.manageServer,
};

/// Rights whose answer is a sentence of its own.
const _ownSentence = {
  'read message history': 'Everyone who sees a channel reads its history.',
  'create private threads':
      'Threads are never private: whoever sees a channel sees its threads.',
  'use activities': 'Each app has its own list of roles that may open it.',
};

/// [names] is the server's list, divided by commas.
String rightsWithoutAPlace(String names) {
  final rights = names.split(', ').where((name) => name.isNotEmpty).toList();
  final sentences = <String>[];
  final comes = <int, List<String>>{};
  final absent = <String>[];
  for (final right in rights) {
    if (_ownSentence[right] case final own?) {
      sentences.add(own);
    } else if (_comesWith[right] case final bit?) {
      (comes[bit] ??= []).add(right);
    } else {
      absent.add(right);
    }
  }
  for (final (bit, label) in Perm.editable) {
    if (comes[bit] case final list?) {
      final verb = list.length == 1 ? 'comes' : 'come';
      sentences.add('${_listed(list)} $verb with "$label".');
    }
  }
  if (absent.isNotEmpty) {
    sentences.add('Nothing here answers to: ${absent.join(', ')}.');
  }
  final these = rights.length == 1 ? 'this' : 'these';
  return 'slim-m has no separate right for $these. ${sentences.join(' ')}';
}

String _listed(List<String> names) {
  final quoted = [
    for (final name in names) '"${name[0].toUpperCase()}${name.substring(1)}"',
  ];
  if (quoted.length == 1) return quoted.single;
  return '${quoted.take(quoted.length - 1).join(', ')} and ${quoted.last}';
}
