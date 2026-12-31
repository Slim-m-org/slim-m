// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The Space an invite is for, above the form that joins it.
///
/// The short form of the landing card: its picture, its name and who invites,
/// so the fields stay above the fold on a phone.
library;

import 'package:flutter/widgets.dart';
import 'package:slimm_api/api.dart';

import '../../../widgets/image_decode.dart';
import '../../../widgets/space_icon.dart';
import '../../members/widgets/invite_landing_card.dart';
import '../widgets/invite_preview_image.dart';
import 'sign_in_join_steps.dart';

/// The picture an invite's Space carries, or null when it has none.
Widget? inviteSpaceIcon(
  BuildContext context, {
  required Uri server,
  required String code,
  required InviteCommunity community,
}) => community.iconUpdatedAt == null
    ? null
    : SpaceIconFrame(
        size: kInviteIconSize,
        child: InvitePreviewImage(
          server: server,
          fetch: (client, maxBytes) =>
              client.fetchInviteIcon(code, maxBytes: maxBytes),
          maxSide: decodeEdge(
            context,
            kInviteIconSize,
            minRatio: 2,
            oversample: 3,
          ),
        ),
      );

/// The address a landing card names, with its port when one was given.
String inviteHostLabel(Uri server) =>
    server.hasPort ? '${server.host}:${server.port}' : server.host;

class SignInInvitedCard extends StatelessWidget {
  const SignInInvitedCard({
    super.key,
    required this.server,
    required this.code,
    required this.community,
  });

  final Uri server;
  final String code;
  final InviteCommunity community;

  /// The card for [server], once [invite]'s code has checked out on it.
  static SignInInvitedCard? maybe(
    HeldInvite invite,
    Uri? server,
    InviteCommunity? community,
  ) => community == null || !invite.acceptedFor(server)
      ? null
      : SignInInvitedCard(
          server: server!,
          code: invite.codeFor(server)!,
          community: community,
        );

  @override
  Widget build(BuildContext context) => InviteLandingCard(
    name: community.name,
    memberCount: community.memberCount,
    invitedBy: community.invitedBy,
    host: inviteHostLabel(server),
    icon: inviteSpaceIcon(
      context,
      server: server,
      code: code,
      community: community,
    ),
  );
}
