// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The names of members in a call, for a sentence about them.
library;

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/widgets.dart' show StringCharacters;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../members/providers/user_profiles.dart';
import '../providers/voice_flags.dart';

/// Said of a member whose name has not loaded.
const _somebody = 'Somebody';

/// The names of [ids] in alphabetical order: as the call says them, else as their profiles do.
List<String> watchCallNames(WidgetRef ref, Set<String> ids) {
  final inCall = ref.watch(
    voiceParticipantsProvider.select(
      (people) => _Names({
        for (final person in people)
          if (ids.contains(person.identity)) person.identity: person.name,
      }),
    ),
  );
  return [
    for (final id in ids)
      inCall.byId[id] ??
          ref.watch(
            userProfileProvider(
              id,
            ).select((profile) => profile.valueOrNull?.displayName),
          ) ??
          _somebody,
  ]..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
}

/// "Ada", "Ada and Ben", or "3 people"; a [brief] sentence shortens a long name to keep room for what follows it.
String namesInSentence(List<String> names, {bool brief = false}) =>
    switch ([for (final name in names) brief ? _shortened(name) : name]) {
      [final one] => one,
      [final a, final b] => '$a and $b',
      _ => '${names.length} people',
    };

const _briefName = 20;

String _shortened(String name) {
  final letters = name.characters;
  if (letters.length <= _briefName) return name;
  return '${letters.take(_briefName - 1).toString().trimRight()}…';
}

class _Names {
  const _Names(this.byId);

  final Map<String, String> byId;

  List<String> get _flat => [
    for (final MapEntry(:key, :value) in byId.entries) ...[key, value],
  ];

  @override
  bool operator ==(Object other) =>
      other is _Names && listEquals(other._flat, _flat);

  @override
  int get hashCode => Object.hashAll(_flat);
}
