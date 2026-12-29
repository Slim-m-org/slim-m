// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What kind of account a picture stands for, which decides its shape: decision
/// 0004 draws every non-human author square.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart';

import '../../../providers/providers.dart';
import 'user_profiles.dart';

enum AvatarSubject {
  person,
  bot,
  webhook;

  static AvatarSubject of(api.UserProfile? profile) {
    if (profile?.isWebhook ?? false) return webhook;
    if (profile?.isBot ?? false) return bot;
    return person;
  }

  AppAvatarShape get shape =>
      this == person ? AppAvatarShape.circle : AppAvatarShape.square;
}

/// Somebody unknown, deleted or still loading reads as a person.
final avatarSubjectProvider = Provider.autoDispose
    .family<AvatarSubject, String>((ref, userId) {
      if (userId.isEmpty ||
          ref.watch(sessionProvider).tokens?.userId == userId) {
        return AvatarSubject.person;
      }
      return ref.watch(
        userProfileProvider(
          userId,
        ).select((profile) => AvatarSubject.of(profile.valueOrNull)),
      );
    });

/// The shape of [userId]'s picture, for a ring or a cut-out that must fit it.
AppAvatarShape watchAvatarShape(WidgetRef ref, String? userId) => userId == null
    ? AppAvatarShape.circle
    : ref.watch(avatarSubjectProvider(userId)).shape;
