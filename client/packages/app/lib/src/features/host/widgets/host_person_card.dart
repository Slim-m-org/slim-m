// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Asks whether who came back from Discord is the owner, which links that
/// account and makes it the way back in after a lost password.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart';

import '../../../providers/toasts.dart';
import '../../auth/widgets/reauth_sheet.dart';
import '../../settings/widgets/settings_section_header.dart';
import '../providers/host_words.dart';
import 'host_action.dart';

class HostPersonCard extends ConsumerStatefulWidget {
  const HostPersonCard(this.known, {super.key});

  /// With a [api.Host.cameAs].
  final api.Host known;

  @override
  ConsumerState<HostPersonCard> createState() => _HostPersonCardState();
}

class _HostPersonCardState extends ConsumerState<HostPersonCard>
    with HostActionState {
  static const _keep = 'connect that account';
  static const _drop = 'send your answer';

  Future<void> _yes() async {
    // The one whose name is on screen now, whatever comes while they type.
    final which = widget.known.cameWhich;
    // Read now, since the card is gone once the answer is in.
    final toasts = ref.read(toastsProvider.notifier);
    void said() => toasts.show('You can now sign in with Discord.');
    if (widget.known.wayBack == null) {
      if (await ask(_keep, () => host.answerPerson(isMe: true, which: which))) {
        said();
      }
      return;
    }
    final controller = host;
    await showReauthSheet(
      context,
      title: 'Is ${widget.known.cameAs} you on Discord?',
      description: 'It takes the place of the account you connected before.',
      submitLabel: 'Yes, that is me',
      onSubmit: (password, _) async {
        try {
          await controller.answerPerson(
            isMe: true,
            which: which,
            password: password,
          );
          said();
          return null;
        } on api.ApiException catch (error, stack) {
          return switch (error) {
            api.ConflictException() ||
            api.UnavailableException() => hostFailure(_keep, error, stack),
            _ => reauthFailure(error, _keep),
          };
        }
      },
    );
  }

  @override
  Widget build(BuildContext context) => SettingsSectionCard(
    title: 'Is ${widget.known.cameAs} you on Discord?',
    description:
        'Your old messages become yours, and you can sign in with Discord.',
    topGap: AppSpacing.s20,
    children: [
      SettingsCardBlock(
        gap: 0,
        children: [
          Wrap(
            spacing: AppSpacing.s8,
            runSpacing: AppSpacing.s8,
            children: [
              AppButton(
                label: 'Yes, that is me',
                busy: isRunning(_keep),
                onPressed: () => unawaited(_yes()),
              ),
              AppButton(
                label: 'No',
                semanticLabel: 'No, that is somebody else',
                busy: isRunning(_drop),
                onPressed: () => unawaited(
                  ask(
                    _drop,
                    () => host.answerPerson(
                      isMe: false,
                      which: widget.known.cameWhich,
                    ),
                  ),
                ),
              ),
            ],
          ),
          failureShown(),
        ],
      ),
    ],
  );
}
