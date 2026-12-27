// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The one Connections row of a linked service: who is linked, and Link or
/// Unlink. Everything about linking happens in the link dialog.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart';

import '../../../discord_link_callback.dart' show LinkService;
import '../../../providers/providers.dart';
import '../../../widgets/run_guarded.dart';
import '../../members/widgets/linked_account_picture.dart';
import '../../move_server/providers/move_server.dart';
import '../providers/link_finish.dart';
import '../providers/link_service.dart';
import '../providers/linked_accounts.dart';
import '../providers/settings_actions.dart';
import 'link_modal.dart';
import 'link_service_mark.dart';
import 'settings_detail_row.dart';
import 'settings_info_line.dart';
import 'settings_hairline.dart';

class LinkedServiceRow extends ConsumerStatefulWidget {
  const LinkedServiceRow({
    super.key,
    required this.service,
    required this.account,
  });

  final LinkService service;

  /// What the member linked; null when nothing is.
  final api.LinkedAccount? account;

  @override
  ConsumerState<LinkedServiceRow> createState() => _LinkedServiceRowState();
}

class _LinkedServiceRowState extends ConsumerState<LinkedServiceRow>
    with GuardedActionState<LinkedServiceRow> {
  bool _busy = false;

  LinkService get _service => widget.service;

  Future<void> _unlink() async {
    setState(() => _busy = true);
    final container = ProviderScope.containerOf(context, listen: false);
    await guard(
      whatFailed: 'unlink ${_service.label}',
      action: () async {
        await _service.unlink(container.read(settingsActionsProvider));
        container.invalidate(myLinkedAccountsProvider);
      },
    );
    if (mounted) setState(() => _busy = false);
  }

  @override
  Widget build(BuildContext context) {
    final account = widget.account;
    final finishing = ref.watch(_service.status) is LinkFinishing;
    // An older server has no claim card to say that linking brings messages.
    final saysCopied =
        _service != LinkService.steam &&
        account == null &&
        !ref.watch(claimCodesOfferedProvider);
    return SettingsRowGroup(
      children: [
        SettingsDetailRow(
          leading: _service == LinkService.discord
              ? _DiscordPicture(account)
              : LinkServiceMark(_service),
          title: _service.label,
          detail: account == null ? 'Not linked' : _service.nameOf(account),
          detailMaxLines: account == null ? null : 1,
          error: actionError,
          onErrorDismiss: clearActionError,
          trailing: AppButton(
            label: account == null ? 'Link' : 'Unlink',
            semanticLabel:
                '${account == null ? 'Link' : 'Unlink'} ${_service.label}',
            size: AppButtonSize.sm,
            variant: account == null
                ? AppButtonVariant.secondary
                : AppButtonVariant.danger,
            disabled: _busy || finishing,
            onPressed: () => unawaited(
              account == null
                  ? showLinkModal(context, _service, start: true)
                  : _unlink(),
            ),
          ),
        ),
        if (saysCopied)
          SettingsInfoLine(
            'Was this Space copied from ${_service.label}? Linking brings '
            'your old messages.',
          ),
      ],
    );
  }
}

class _DiscordPicture extends ConsumerWidget {
  const _DiscordPicture(this.account);

  final api.LinkedAccount? account;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    const mark = LinkServiceMark(LinkService.discord);
    final userId = ref.watch(sessionProvider).tokens?.userId;
    final linked = account;
    if (linked == null || userId == null) return mark;
    return LinkedAccountPicture(
      userId: userId,
      account: linked,
      size: AppAvatarSize.s32,
      fallback: mark,
    );
  }
}
