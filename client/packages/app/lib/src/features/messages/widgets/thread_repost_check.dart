// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Finding out, for a row that names a thread, whether its message re-posts somebody blocked.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../members/providers/blocks_controller.dart';
import '../../members/providers/user_profiles.dart';
import '../providers/repost_checker.dart';

/// Called from the row's build; asks nothing while nobody is blocked.
void checkThreadForRepost(
  WidgetRef ref,
  QuotedMessage parent,
  String? authorId,
) {
  if (!ref.watch(blocksProvider.select((s) => s.ids.isNotEmpty))) return;
  if (_mayRepost(ref, authorId)) {
    ref.watch(threadsRepostCheckerProvider).check([parent]);
  }
}

/// Only a bot can re-post. An author who is gone or could not be looked up may have been one.
bool _mayRepost(WidgetRef ref, String? authorId) {
  if (authorId == null) return true;
  return ref.watch(
    userProfileProvider(authorId).select(
      (author) => switch (author) {
        AsyncData(:final value) => value?.isBot ?? true,
        AsyncError() => true,
        _ => false,
      },
    ),
  );
}
