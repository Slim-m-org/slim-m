// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// "Remember my Spaces" under Account and security, the same in every Space: the
/// official one keeps the locked list of the others (decision 0174).
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart';

import '../../../api_failure.dart';
import '../../accounts/providers/account_providers.dart'
    show accountHostProvider;
import '../../auth/widgets/reauth_sheet.dart';
import '../../settings/widgets/settings_detail_row.dart';
import '../../settings/widgets/settings_section_header.dart';
import '../../settings/widgets/settings_toggle_row.dart';
import '../providers/space_list_keeper.dart';
import '../providers/space_list_lock.dart';
import '../providers/space_list_providers.dart';
import '../providers/space_list_records.dart';

class SpaceListSection extends ConsumerStatefulWidget {
  const SpaceListSection({super.key});

  static const title = 'Your Spaces on new devices';

  @override
  ConsumerState<SpaceListSection> createState() => _SpaceListSectionState();
}

class _SpaceListSectionState extends ConsumerState<SpaceListSection> {
  String? _error;
  bool _busy = false;

  Future<void> _askAndTurnOn({
    required String title,
    required String description,
    required String submitLabel,
    bool startOver = false,
  }) async {
    final container = ProviderScope.containerOf(context, listen: false);
    final keeper = container.read(spaceListKeeperProvider);
    if (keeper == null) return;
    setState(() => _error = null);
    await showReauthSheet(
      context,
      title: title,
      description: description,
      submitLabel: submitLabel,
      dangerous: startOver,
      onSubmit: (password, _) =>
          _turnOn(keeper, password, startOver: startOver),
    );
    container.invalidate(spaceListHereProvider);
  }

  /// Null once it is on, otherwise the sentence for the sheet.
  Future<String?> _turnOn(
    SpaceListKeeper keeper,
    String password, {
    required bool startOver,
  }) async {
    try {
      final opened = await keeper.turnOn(password, startOver: startOver);
      return opened
          ? null
          : 'This password does not open the list. If it was reset, start a '
                'new list.';
    } on SpaceListTooNew {
      return _tooNew;
    } on SpaceListTooBig {
      return _tooBig;
    } on api.ApiException catch (e, stack) {
      keeper.host.logged(
        () =>
            api.reportFailure(api.LogTag.auth, 'remember the Spaces', e, stack),
      );
      return e is api.NotFoundException && keeper.saved.on
          ? noListsKept(keeper.host.official.host)
          : reauthFailure(e, 'remember your Spaces');
    }
  }

  Future<void> _turnOff() async {
    final container = ProviderScope.containerOf(context, listen: false);
    final keeper = container.read(spaceListKeeperProvider);
    if (keeper == null) return;
    setState(() {
      _error = null;
      _busy = true;
    });
    String? failure;
    try {
      await keeper.turnOff();
    } on api.ApiException catch (e, stack) {
      failure = keeper.host.logged(
        () =>
            reportFailureSentence(api.LogTag.auth, 'delete the list', e, stack),
      );
    }
    container.invalidate(spaceListHereProvider);
    if (!mounted) return;
    setState(() {
      _busy = false;
      _error = failure;
    });
  }

  void _goToOfficial() {
    final container = ProviderScope.containerOf(context, listen: false);
    final host = container.read(accountHostProvider);
    final official = container.read(spaceListKeeperProvider)?.host.official;
    if (host == null || official == null) return;
    unawaited(goToOfficialSpace(host, official));
  }

  static const _tooNew = 'A newer slim-m wrote this list. Update to see it.';
  static const _tooBig = 'The list is full. Remove a Space from it.';

  @override
  Widget build(BuildContext context) {
    final keeper = ref.watch(spaceListProvider);
    final here = ref.watch(spaceListHereProvider).valueOrNull;
    if (keeper == null || here == null || here == SpaceListHere.cannot) {
      return const SizedBox.shrink();
    }
    final official = keeper.host.official.host;
    final kept = here == SpaceListHere.on || here == SpaceListHere.notOpen;
    return SettingsSectionCard(
      title: SpaceListSection.title,
      description:
          'Your other Spaces show up, signed out, wherever you sign in.',
      children: [
        if (here == SpaceListHere.noAccount)
          SettingsDetailRow(
            title: _remember,
            detail: 'Needs an account in the official Space, $official.',
            trailing: AppButton(
              label: 'Sign in',
              size: AppButtonSize.sm,
              semanticLabel: 'Sign in to $official',
              onPressed: _goToOfficial,
            ),
          )
        else
          _switchRow(keeper, official, kept: kept),
        if (here == SpaceListHere.notOpen) ..._notOpen(keeper),
        if (here == SpaceListHere.on) ..._spaces(keeper),
        if (kept)
          SettingsCardBlock(
            children: [
              Text(
                whatTheListIs(official),
                style: AppText.caption.copyWith(
                  color: Theme.of(
                    context,
                  ).extension<AppTokens>()!.textSecondary,
                ),
              ),
            ],
          ),
      ],
    );
  }

  static const _remember = 'Remember my Spaces';

  Widget _switchRow(
    SpaceListKeeper keeper,
    String official, {
    required bool kept,
  }) {
    final trial = keeper.host.spaces().any(
      (space) => space.trial && keeper.host.isOfficial(space.origin),
    );
    return SettingsDetailRow(
      title: _remember,
      detail: trial
          ? 'Set a password for your account in $official first.'
          : keeper.working
          ? 'Opening the list...'
          : 'Kept locked in the official Space, $official.',
      error: _error ?? (kept ? _whatIsWrong(keeper, official) : null),
      onErrorDismiss: _error == null
          ? null
          : () => setState(() => _error = null),
      trailing: AppToggle(
        value: kept,
        semanticLabel: _remember,
        onChanged: _busy || trial
            ? null
            : (next) => unawaited(
                next
                    ? _askAndTurnOn(
                        title: _remember,
                        description:
                            '${whatTheListIs(official)} '
                            'Enter your password there.',
                        submitLabel: 'Turn on',
                      )
                    : _turnOff(),
              ),
      ),
    );
  }

  /// Being offline must not look like done.
  String? _whatIsWrong(SpaceListKeeper keeper, String official) =>
      switch (keeper.problem) {
        SpaceListProblem.tooNew => _tooNew,
        SpaceListProblem.tooBig => _tooBig,
        SpaceListProblem.notKept => noListsKept(official),
        SpaceListProblem.notReached =>
          unwrittenSentence(keeper) ??
              'Could not reach $official, so this may be out of date.',
        SpaceListProblem.notOpen => unwrittenSentence(keeper),
        null => null,
      };

  List<Widget> _notOpen(SpaceListKeeper keeper) => [
    SettingsDetailRow(
      title: 'Not opened on this device',
      detail: keeper.store.forgetsKey
          ? 'This browser asks for your password after each reload.'
          : 'Your password opens the list.',
      trailing: AppButton(
        label: 'Open',
        size: AppButtonSize.sm,
        semanticLabel: 'Open the list of Spaces',
        onPressed: () => unawaited(
          _askAndTurnOn(
            title: 'Open your list of Spaces',
            description:
                'Your password in ${keeper.host.official.host} opens it on this '
                'device.',
            submitLabel: 'Open',
          ),
        ),
      ),
    ),
    SettingsDetailRow(
      title: 'Start a new list',
      detail: 'For when your password was reset.',
      trailing: AppButton(
        label: 'Start',
        size: AppButtonSize.sm,
        semanticLabel: 'Start a new list of Spaces',
        onPressed: () => unawaited(
          _askAndTurnOn(
            title: 'Start a new list?',
            description:
                'Your password in ${keeper.host.official.host} replaces the old '
                "list with this device's Spaces.",
            submitLabel: 'Start a new list',
            startOver: true,
          ),
        ),
      ),
    ),
  ];

  /// Every Space on the list, with a switch where this device could put it back.
  List<Widget> _spaces(SpaceListKeeper keeper) {
    final signedIn = keeper.signedInHere;
    final here = {
      for (final space in keeper.host.spaces())
        if (space.signedIn) space.origin,
    };
    final others = keeper.listed.where((s) => !here.contains(s.origin));
    if (signedIn.isEmpty && others.isEmpty) return const [];
    return [
      const SettingsGroupLabelRow('On the list'),
      for (final space in signedIn)
        SettingsToggleRow(
          label: space.name,
          description: space.shownAddress,
          semanticLabel: 'Keep ${space.name} on the list',
          value: !keeper.leftOut(space.origin),
          onChanged: (on) => unawaited(_setLeftOut(keeper, space, !on)),
        ),
      for (final space in others)
        SettingsDetailRow(
          title: space.name,
          detail: '${space.shownAddress}, signed out on this device',
        ),
    ];
  }

  Future<void> _setLeftOut(
    SpaceListKeeper keeper,
    ListedSpace space,
    bool leftOut,
  ) => keeper.setLeftOut(space, leftOut: leftOut);
}

/// What is kept and who could read it, before switching on and for as long as it is on.
String whatTheListIs(String official) =>
    "slim-m's own server, $official, keeps the address and name of each Space "
    'and your username there, locked with your password. We run that server, so '
    'we could open the list by changing its program to catch your password. '
    'Your other Spaces are not told.';
