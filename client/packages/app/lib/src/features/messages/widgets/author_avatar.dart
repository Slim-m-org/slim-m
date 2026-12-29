// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The picture beside a message author's name: a post's own, the account's,
/// or the initials of the name shown.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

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
      return UserAvatar.posted(
        name: author.name,
        size: size,
        image: bytes == null ? null : avatarPicture(context, bytes, size),
      );
    }
    return UserAvatar(userId: author.userId, name: author.name, size: size);
  }
}
