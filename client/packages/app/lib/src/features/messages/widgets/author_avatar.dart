// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The picture beside a message author's name: a post's own, the account's,
/// or the initials of the name shown.
library;

import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../members/widgets/user_avatar.dart';
import '../providers/link_preview.dart';
import 'author_label.dart';

/// Always [size] square, whether the picture has come, is on its way or never
/// will: a row must not move when it does.
class AuthorAvatar extends ConsumerWidget {
  const AuthorAvatar({super.key, required this.author, required this.size});

  final ShownAuthor author;
  final double size;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (author.picture case final token?) {
      final bytes = ref.watch(linkPreviewImageBytesProvider(token)).valueOrNull;
      return UserAvatar(
        // Without the account, whose own picture is not what this post shows.
        userId: null,
        name: author.name,
        size: size,
        image: bytes == null ? null : avatarPicture(context, bytes, size),
      );
    }
    final profile = author.profile;
    if (profile != null &&
        profile.isWebhook &&
        profile.avatarUpdatedAt == null) {
      return _WebhookMark(size: size);
    }
    return UserAvatar(userId: author.userId, name: author.name, size: size);
  }
}

/// A webhook that was never given a picture.
class _WebhookMark extends StatelessWidget {
  const _WebhookMark({required this.size});

  final double size;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    return Container(
      width: size,
      height: size,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: tokens.surfaceRaised,
        border: Border.all(color: tokens.borderSubtle),
        borderRadius: BorderRadius.circular(AppRadii.control),
      ),
      child: Icon(
        AppIcons.code,
        size: math.min(AppSizes.icon20, size * 0.6),
        color: tokens.textSecondary,
      ),
    );
  }
}
