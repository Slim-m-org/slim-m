// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// When an import is offered to a Space that has none: while the Space is new,
/// since old messages cannot go into channels a Space already uses.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' show UserProfile;

import '../../members/providers/member_presence.dart';

bool isNewSpace(List<UserProfile> members) =>
    members.where((m) => !m.isBot && !m.isImported).length <= 1;

/// New means no person but the owner is a member, whatever was written; bots
/// and copied people are not counted. Null until the members are known.
final spaceIsNewProvider = Provider.autoDispose<bool?>(
  (ref) => ref.watch(
    membersProvider.select(
      (members) => switch (members.valueOrNull) {
        final known? => isNewSpace(known),
        null => null,
      },
    ),
  ),
);
