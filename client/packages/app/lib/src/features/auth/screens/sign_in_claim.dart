// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What the sign-in screen shows in place of its form while a fresh server waits for its owner's link.
library;

import 'package:flutter/material.dart';
import 'package:slimm_api/api.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../../widgets/server_notice.dart';
import '../providers/own_server.dart';

/// Whether registering on [server] needs a claim token this page was not opened with.
bool waitsForOwner(Version? probed, Uri? server, Uri? page, String? token) =>
    probed != null &&
    probed.claimTokenRequired &&
    (token == null || server == null || !isPageServer(server, page));

class ClaimLockedNotice extends StatelessWidget {
  const ClaimLockedNotice({super.key, required this.onUseDifferentSpace});

  final VoidCallback onUseDifferentSpace;

  @override
  Widget build(BuildContext context) => Column(
    mainAxisSize: MainAxisSize.min,
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      const ServerNotice(
        icon: AppIcons.info,
        message:
            'This Space is not set up yet. Its owner opens it with their '
            'own link.',
      ),
      const SizedBox(height: AppSpacing.s16),
      Center(
        child: AppButton(
          label: 'Use a different Space',
          variant: AppButtonVariant.ghost,
          onPressed: onUseDifferentSpace,
        ),
      ),
    ],
  );
}
