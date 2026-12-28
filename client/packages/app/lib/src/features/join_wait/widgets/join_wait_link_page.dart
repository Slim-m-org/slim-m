// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Linking the account somebody had where the Space was copied from.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' show JoinLinkStep, LinkedAccount;
import 'package:slimm_design_system/design_system.dart';

import '../../../discord_link_callback.dart' show LinkService;
import '../../settings/providers/link_service.dart';
import '../../settings/providers/linked_accounts.dart';
import '../../settings/widgets/link_modal.dart';
import '../../settings/widgets/link_outcomes.dart';
import '../../settings/widgets/link_service_mark.dart';
import '../../settings/widgets/settings_detail_row.dart';
import '../../settings/widgets/settings_section_header.dart';
import '../providers/join_wait_controller.dart';
import 'join_wait_frame.dart';

class JoinWaitLinkPage extends ConsumerWidget {
  const JoinWaitLinkPage({super.key, required this.place, required this.link});

  final JoinWaitPlace place;
  final JoinLinkStep? link;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // Whether the account just linked was there is the server's to say.
    ref.listen(myLinkedAccountsProvider, (before, now) {
      if (now.hasValue && !now.isLoading && before?.hasValue == true) {
        unawaited(ref.read(joinWaitProvider.notifier).refresh());
      }
    });
    final linked = ref.watch(myLinkedAccountsProvider).valueOrNull ?? const [];
    final services = [
      for (final provider in link?.providers ?? const <String>[])
        ?LinkService.values.asNameMap()[provider],
    ];
    final notFound = link?.notFound ?? false;
    final from = services.map((service) => service.label).join(' and ');
    return LinkOutcomes(
      child: JoinWaitFrame(
        place: place,
        title: 'Link your old account',
        subtitle: services.isEmpty
            ? 'Accounts cannot be linked right now. Somebody can still let '
                  'you in.'
            : 'This Space was copied from $from. Link the account you had '
                  'there.',
        body: services.isEmpty
            ? const SizedBox.shrink()
            : Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  SettingsSectionCard(
                    topGap: 0,
                    children: [
                      for (final service in services)
                        _ServiceRow(
                          service,
                          account: linked
                              .where((l) => l.provider == service.name)
                              .firstOrNull,
                          isNotFound: notFound,
                        ),
                    ],
                  ),
                  Semantics(
                    liveRegion: notFound,
                    child: JoinWaitNote(
                      notFound
                          ? 'That account was not in the old place, or somebody '
                                'came in with it already. Link '
                                'another one, or wait until somebody lets '
                                'you in.'
                          : 'No account there? Somebody can still let you in.',
                    ),
                  ),
                ],
              ),
      ),
    );
  }
}

class _ServiceRow extends StatelessWidget {
  const _ServiceRow(
    this.service, {
    required this.account,
    required this.isNotFound,
  });

  final LinkService service;
  final LinkedAccount? account;
  final bool isNotFound;

  @override
  Widget build(BuildContext context) {
    final isAgain = account != null && isNotFound;
    return SettingsDetailRow(
      leading: LinkServiceMark(service),
      title: service.label,
      detail: account == null ? null : service.nameOf(account!),
      trailing: AppButton(
        label: isAgain ? 'Link another' : 'Link ${service.label}',
        semanticLabel: isAgain ? 'Link another ${service.label} account' : null,
        variant: isAgain
            ? AppButtonVariant.secondary
            : AppButtonVariant.primary,
        onPressed: () =>
            unawaited(showLinkModal(context, service, start: true)),
      ),
      stackTrailingWhenNarrow: true,
      stackBelowWidth: 320,
    );
  }
}
