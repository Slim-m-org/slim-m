// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The one page that tells somebody their old messages are here: where the
/// Space came from, linking the account they had there, and what it brought.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' show ClaimRequestState, ImportOrigin;
import 'package:slimm_design_system/design_system.dart';

import '../../../discord_link_callback.dart' show LinkService;
import '../../../format.dart';
import '../../../providers/providers.dart';
import '../../auth/providers/trial_account.dart';
import '../../auth/widgets/keep_trial_sheet.dart';
import '../../move_server/providers/claim_requests.dart';
import '../../move_server/providers/move_server.dart'
    show claimCodesOfferedProvider;
import '../../move_server/providers/old_places.dart';
import '../../move_server/widgets/claim_code_row.dart';
import '../../move_server/widgets/claim_request_row.dart';
import '../../settings/providers/link_service.dart';
import '../../settings/providers/linked_accounts.dart';
import '../../settings/widgets/link_modal.dart';
import '../../settings/widgets/link_outcomes.dart';
import '../../settings/widgets/link_service_mark.dart';
import '../../settings/widgets/settings_detail_row.dart';
import '../../settings/widgets/settings_section_header.dart';
import '../providers/first_run_controller.dart';
import 'first_run_frame.dart';

const oldMessagesTitle = 'Get your old messages back';

class OldMessagesPage extends ConsumerStatefulWidget {
  const OldMessagesPage({super.key});

  @override
  ConsumerState<OldMessagesPage> createState() => _OldMessagesPageState();
}

class _OldMessagesPageState extends ConsumerState<OldMessagesPage> {
  final _wayOn = FocusNode();

  @override
  void initState() {
    super.initState();
    // Focus is on the way past the page, as on every step of the setup.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _wayOn.requestFocus();
    });
  }

  @override
  void dispose() {
    _wayOn.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final isTrial =
        ref.watch(effectiveMeProvider.select((me) => me?.trial)) ?? false;
    final standing = ref.watch(myOldPlacesProvider);
    final places = standing.valueOrNull ?? const <MyOldPlace>[];
    final request = ref.watch(
      myClaimsProvider.select((claims) => claims.valueOrNull?.request),
    );
    final hasActed =
        request?.state == ClaimRequestState.waiting ||
        places.any((place) => place.standing != OldPlaceStanding.open);
    return LinkOutcomes(
      child: FirstRunFrame(
        step: 0,
        stepCount: 1,
        title: oldMessagesTitle,
        subtitle: places.isEmpty ? null : _subtitle(places, isTrial: isTrial),
        body: standing.hasValue
            ? _Places(places, isTrial: isTrial)
            : standing.hasError
            ? AppErrorState(
                message: 'Could not look for your old messages.',
                onRetry: () => refreshMyLinks(
                  ProviderScope.containerOf(context, listen: false),
                ),
              )
            : const LinearProgressIndicator(),
        onSkip: null,
        isContinueQuiet: !hasActed,
        continueLabel: hasActed ? 'Continue' : 'Not now',
        continueFocus: _wayOn,
        onContinue: () => unawaited(
          ref.read(firstRunControllerProvider.notifier).answerOldMessages(),
        ),
      ),
    );
  }
}

String _subtitle(List<MyOldPlace> places, {required bool isTrial}) {
  final from = 'This Space was copied from ${servicesOf(places)}.';
  final open = places.where((p) => p.standing == OldPlaceStanding.open);
  if (open.isEmpty) return from;
  if (isTrial) return '$from Your old messages can become yours again.';
  return open.any((place) => place.isLinkable)
      ? '$from Link your account and your old messages become yours again.'
      : '$from Say who you were and your old messages become yours again.';
}

class _Places extends ConsumerWidget {
  const _Places(this.places, {required this.isTrial});

  final List<MyOldPlace> places;
  final bool isTrial;

  bool _isAny(OldPlaceStanding standing) =>
      places.any((place) => place.standing == standing);

  bool get _isUnclaimed =>
      _isAny(OldPlaceStanding.open) || _isAny(OldPlaceStanding.inVain);

  String? _whenOtherWays({required bool canLink}) {
    if (_isAny(OldPlaceStanding.inVain)) {
      return 'If you had another name there, or cannot sign in.';
    }
    return canLink ? 'If you can no longer sign in there.' : null;
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final canLink = places.any((place) => place.isLinkable);
    final isAsking = ref.watch(
      myClaimsProvider.select((claims) => claims.valueOrNull?.request != null),
    );
    final others = [
      if (ref.watch(claimRequestsOfferedProvider)) const ClaimRequestRow(),
      if (ref.watch(claimCodesOfferedProvider)) const ClaimCodeRow(),
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SettingsSectionCard(
          topGap: 0,
          children: [
            for (final place in places) _PlaceRow(place, isTrial: isTrial),
            if (isTrial) const _PasswordFirst(),
          ],
        ),
        if (!isTrial && others.isNotEmpty && (_isUnclaimed || isAsking))
          SettingsSectionCard(
            title: canLink ? 'Other ways' : null,
            description: _whenOtherWays(canLink: canLink),
            topGap: canLink ? AppSpacing.s20 : AppSpacing.s12,
            children: others,
          ),
      ],
    );
  }
}

class _PlaceRow extends StatelessWidget {
  const _PlaceRow(this.my, {required this.isTrial});

  final MyOldPlace my;
  final bool isTrial;

  LinkService get _service => serviceOf(my.origin);

  String get _kind => switch (my.origin) {
    ImportOrigin.discord => 'Discord server',
    ImportOrigin.slack => 'Slack workspace',
  };

  String? get _detail => switch (my.standing) {
    OldPlaceStanding.open => my.place.name == null ? null : _kind,
    OldPlaceStanding.checking => 'Looking for your old messages...',
    OldPlaceStanding.inVain =>
      '${_service.nameOf(my.account!)} is linked, but no old messages came '
          'with it.',
    OldPlaceStanding.claimed => switch (my.place.messages) {
      null => 'Your old messages are yours again.',
      0 => 'Your old account is yours again. It had no messages.',
      1 => '1 message is yours again.',
      final many => '${formatCount(many)} messages are yours again.',
    },
  };

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final isInVain = my.standing == OldPlaceStanding.inVain;
    final canLink =
        !isTrial &&
        my.isLinkable &&
        (isInVain || my.standing == OldPlaceStanding.open);
    return Semantics(
      liveRegion: my.standing != OldPlaceStanding.open,
      child: SettingsDetailRow(
        leading: LinkServiceMark(_service),
        title: my.place.name ?? _kind,
        detail: _detail,
        trailing: my.standing == OldPlaceStanding.claimed
            ? Icon(
                AppIcons.allPassed,
                size: AppSizes.icon20,
                color: tokens.accent,
              )
            : canLink
            ? AppButton(
                label: isInVain ? 'Link another' : 'Link ${_service.label}',
                semanticLabel: isInVain
                    ? 'Link another ${_service.label} account'
                    : null,
                variant: isInVain
                    ? AppButtonVariant.secondary
                    : AppButtonVariant.primary,
                onPressed: () =>
                    unawaited(showLinkModal(context, _service, start: true)),
              )
            : null,
        stackTrailingWhenNarrow: canLink,
        stackBelowWidth: 320,
      ),
    );
  }
}

/// Without one the account goes after some days, and the messages with it.
class _PasswordFirst extends StatelessWidget {
  const _PasswordFirst();

  @override
  Widget build(BuildContext context) => SettingsDetailRow(
    icon: AppIcons.changePassword,
    title: 'Set a password first',
    detail: 'Only an account that stays can get old messages.',
    trailing: AppButton(
      label: 'Set a password',
      variant: AppButtonVariant.primary,
      onPressed: () {
        final container = ProviderScope.containerOf(context, listen: false);
        unawaited(
          showKeepTrialSheet(
            context,
            onSubmit: (password) => keepTrialAccount(container, password),
          ),
        );
      },
    ),
    stackTrailingWhenNarrow: true,
    stackBelowWidth: 360,
  );
}
