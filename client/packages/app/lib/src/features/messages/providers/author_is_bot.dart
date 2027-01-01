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

/// Who wrote a text and when its latest words were written, null while it is
/// still being sent.
typedef Written = ({String? authorId, int? at});

/// Whether `[words](address)` in a text is a link: for a bot, a webhook and
/// what was copied from elsewhere, not for what people write here (decision
/// 0138, addition). What is older than its author's account was copied: the
/// person claimed it, and it was not written here.
final writesMaskedLinksProvider = Provider.family<bool, Written>(
  (ref, written) => ref.watch(
    batchProfilesControllerProvider.select((m) {
      final author = authorResolution(m, written.authorId ?? '').profile;
      final at = written.at;
      return author != null &&
          (author.isBot ||
              author.isWebhook ||
              author.isImported ||
              (at != null && at < author.createdAt));
    }),
  ),
);
