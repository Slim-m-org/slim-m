// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Whether a message author resolves to a bot; false until the profile loads.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../members/providers/user_profiles.dart';

final authorIsBotProvider = Provider.family<bool, String?>(
  (ref, authorId) => ref.watch(
    batchProfilesControllerProvider.select(
      (m) => authorResolution(m, authorId ?? '').profile?.isBot ?? false,
    ),
  ),
);

/// Whether `[words](address)` in what [authorId] wrote is a link: for a bot, a
/// webhook and what was copied from elsewhere, not for people here (decision
/// 0138, addition).
final writesMaskedLinksProvider = Provider.family<bool, String?>(
  (ref, authorId) => ref.watch(
    batchProfilesControllerProvider.select((m) {
      final author = authorResolution(m, authorId ?? '').profile;
      return author != null &&
          (author.isBot || author.isWebhook || author.isImported);
    }),
  ),
);
