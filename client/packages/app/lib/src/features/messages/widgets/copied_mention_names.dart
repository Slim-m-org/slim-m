// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The names a copied text calls people by now, for the lines that preview it.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;

import '../../members/providers/user_profiles.dart';
import 'copied_mentions.dart';

/// Looks up whoever is in a list of mentions, asking for those not known yet.
NameOf watchNamesOf(WidgetRef ref, List<api.CopiedMention> mentions) {
  final names = {
    for (final id in {for (final one in mentions) one.userId})
      id: ref.watch(
        knownProfileProvider(id).select((found) => found.profile?.displayName),
      ),
  };
  return (userId) => names[userId];
}

/// [content] for a preview, with the names of whoever [mentions] means.
String watchWithPeople(
  WidgetRef ref,
  String content,
  List<api.CopiedMention> mentions,
) => withPeople(content, mentions, nameOf: watchNamesOf(ref, mentions));
