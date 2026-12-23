// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The notices that say why the sign-in screen is showing when the person did
/// not walk there themselves.
library;

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../../providers/providers.dart';
import '../../../providers/web_session.dart';
import '../../../widgets/server_notice.dart';
import '../../share/widgets/share_waiting_notice.dart';
import '../providers/pending_sign_outs.dart';
import 'sign_in_session_ended_notice.dart';

class SignInReasonNotices extends StatelessWidget {
  const SignInReasonNotices({super.key, this.server});

  /// The address in the form's own field, null while it does not parse.
  final Uri? server;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      const SessionEndedNotice(),
      const ShareWaitingNotice(),
      _UnfinishedSignOutNotice(server: server),
      _NoStayingSignedInNotice(server: server),
    ],
  );
}

/// Says that an earlier sign-out has not reached the server, until it has.
class _UnfinishedSignOutNotice extends ConsumerWidget {
  const _UnfinishedSignOutNotice({required this.server});

  final Uri? server;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final Uri at = server ?? ref.watch(serverUrlProvider);
    final pending = ref.watch(pendingSignOutsProvider);
    return ListenableBuilder(
      listenable: pending,
      builder: (context, _) => pending.waitsFor(at)
          ? const Padding(
              padding: EdgeInsets.only(bottom: AppSpacing.s8),
              child: ServerNotice(
                icon: AppIcons.info,
                message:
                    'The server did not answer, so your sign-out is not '
                    'finished yet. Trying again.',
              ),
            )
          : const SizedBox.shrink(),
    );
  }
}

/// Says up front that a reload will ask again, where this browser keeps no session (decision 0141).
class _NoStayingSignedInNotice extends ConsumerWidget {
  const _NoStayingSignedInNotice({required this.server});

  final Uri? server;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final page = ref.watch(webPageProvider);
    if (page == null) return const SizedBox.shrink();
    final reason = webSessionMemoryReasonFor(
      server ?? ref.watch(serverUrlProvider),
      page: page,
    );
    if (reason == null) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpacing.s8),
      child: ServerNotice(
        icon: AppIcons.info,
        message: switch (reason) {
          WebSessionMemoryReason.otherOrigin =>
            'This browser does not stay signed in to a Space on another '
                'address. A reload asks you to sign in again.',
          WebSessionMemoryReason.insecurePage =>
            'This page is not on https, so this browser does not stay signed '
                'in. A reload asks you to sign in again.',
        },
      ),
    );
  }
}
