// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A server's name and icon as its own container knows them.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../../widgets/space_icon.dart';
import '../../../providers/server_info.dart';
import '../providers/account_providers.dart';
import 'from_container.dart';

typedef ServerIdentityBuilder =
    Widget Function(BuildContext context, String name, int? iconUpdatedAt);

/// Builds [builder] with [entry]'s name and icon as its own container holds
/// them: an inactive account's are fetched with its session, not the one on screen.
///
/// It listens to that container and mounts no scope for it. The root's scope
/// stays the only one a container has (docs/internals.md, account scopes).
class ServerIdentity extends StatelessWidget {
  const ServerIdentity({super.key, required this.entry, required this.builder});

  final AccountEntry entry;
  final ServerIdentityBuilder builder;

  @override
  Widget build(BuildContext context) => FromContainer(
    container: entry.container,
    provider: serverInfoProvider,
    builder: (context, info) => builder(
      context,
      info.valueOrNull?.displayName ?? entry.account.serverUrl.host,
      info.valueOrNull?.iconUpdatedAt,
    ),
  );
}

/// The server's icon, or its first letter on the placeholder square.
class ServerIconTile extends StatelessWidget {
  const ServerIconTile({
    super.key,
    required this.entry,
    required this.name,
    required this.iconUpdatedAt,
    required this.size,
  });

  /// Whose icon: it is fetched through this account's container.
  final AccountEntry entry;
  final String name;
  final int? iconUpdatedAt;
  final double size;

  @override
  Widget build(BuildContext context) {
    final at = iconUpdatedAt;
    if (at != null) {
      return FromContainer(
        container: entry.container,
        provider: spaceIconBytesProvider(at),
        builder: (context, bytes) =>
            SpaceIconImage(bytes: bytes.valueOrNull, size: size),
      );
    }
    return SpaceLetterTile(name: name, size: size);
  }
}

/// The first letter of a Space on the placeholder square.
class SpaceLetterTile extends StatelessWidget {
  const SpaceLetterTile({super.key, required this.name, required this.size});

  final String name;
  final double size;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    return SpaceIconFrame(
      size: size,
      child: Center(
        child: Text(
          name.isEmpty ? '?' : name.characters.first.toUpperCase(),
          style: AppText.caption.copyWith(color: tokens.textSecondary),
        ),
      ),
    );
  }
}
