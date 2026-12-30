// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The picture each call-panel row carries: the cached avatar baked once per person and picture, initials until it arrives (decision 0096).
library;

import 'dart:typed_data';
import 'dart:ui' show Color;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_design_system/design_system.dart'
    show AppAvatarShape, initialsFor;

import '../../members/providers/avatar_bytes.dart';
import '../../members/providers/avatar_subject.dart';
import '../../members/providers/profile_colour_key.dart';
import '../../members/providers/profile_colour.dart';
import 'call_overlay_avatar_render.dart';

/// A baked picture and the key that names which one it is.
class OverlayAvatar {
  const OverlayAvatar({required this.key, required this.png});

  final String key;
  final Uint8List png;
}

/// Who a picture is for: the user id, and the name its initials come from.
typedef OverlayAvatarWho = ({String id, String name});

typedef OverlayAvatarRenderer =
    Future<Uint8List> Function({
      required String name,
      required Color colour,
      Uint8List? picture,
      bool square,
    });

/// The baker behind a seam; a test supplies bytes without an engine.
final overlayAvatarRendererProvider = Provider<OverlayAvatarRenderer>(
  (ref) => renderOverlayAvatar,
);

/// Initials first, then the picture when its bytes land, and again when the person changes it.
final callOverlayAvatarProvider = FutureProvider.autoDispose
    .family<OverlayAvatar, OverlayAvatarWho>((ref, who) async {
      final (:version, bytes: picture) = ref.watch(
        currentAvatarProvider(who.id),
      );
      final square =
          ref.watch(avatarSubjectProvider(who.id)).shape ==
          AppAvatarShape.square;
      final colour = personColour(
        who.id,
        ref.watch(profileColourKeyProvider(who.id)),
      );
      final png = await ref.watch(overlayAvatarRendererProvider)(
        name: who.name,
        colour: colour,
        picture: picture,
        square: square,
      );
      return OverlayAvatar(
        key:
            '$version/${picture != null}/$square/${colour.toARGB32()}/${initialsFor(who.name)}',
        png: png,
      );
    });
