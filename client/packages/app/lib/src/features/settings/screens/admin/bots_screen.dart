// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Provisioning bots and their permission grant. See
/// `docs/decisions/0028-bot-accounts.md`.
///
/// The token is shown once, here, and unrecoverable afterwards.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart';

import '../../../../permissions.dart';
import '../../../../providers/admin_providers.dart';
import '../../../../providers/providers.dart';
import '../../../../routing/routes.dart';
import '../../../../widgets/labeled_field.dart';
import '../../../members/widgets/bot_discord_rights.dart';
import '../../../members/widgets/bot_permission_toggles.dart';
import '../../../../widgets/run_guarded.dart';
import '../../providers/secret_reveal.dart';
import '../../widgets/admin_token_password.dart';
import '../../widgets/bot_env_block.dart';
import '../../widgets/settings_disclosure.dart';
import '../../widgets/settings_empty.dart';
import '../../widgets/settings_secret_reveal.dart';
import '../../widgets/settings_section_header.dart';
import '../settings_screen_scaffold.dart';
import 'bot_member_list_section.dart';
import 'bot_row.dart';
export 'bot_permissions_sheet.dart' show showBotPermissionsSheet;
export 'bot_prefix_sheet.dart' show showBotPrefixSheet;
import '../../../../action_labels.dart';

class BotsScreen extends StatelessWidget {
  const BotsScreen({super.key});

  @override
  Widget build(BuildContext context) => const SettingsScreenScaffold(
    title: 'Bots',
    backTooltip: 'Back to Space settings',
    backFallback: Routes.spaceSettings,
    child: BotsPane(),
  );
}

class BotsPane extends ConsumerStatefulWidget {
  const BotsPane({super.key});

  @override
  ConsumerState<BotsPane> createState() => _BotsPaneState();
}

class _BotsPaneState extends ConsumerState<BotsPane>
    with GuardedActionState<BotsPane> {
  final _username = TextEditingController();
  final _prefix = TextEditingController();
  final _usernameFocus = FocusNode();
  bool _nameMissing = false;
  bool _busy = false;

  /// The bot's managed-role grant. Defaults to none.
  int _permissions = 0;
  List<String> _discordRights = const [];

  final _revealKey = GlobalKey();

  void _scrollToReveal() {
    // The reveal sits above the list, so a re-issue from a low row must scroll to it.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final revealed = _revealKey.currentContext;
      if (revealed == null || !revealed.mounted) return;
      unawaited(
        Scrollable.ensureVisible(
          revealed,
          duration: const Duration(milliseconds: 200),
        ),
      );
    });
  }

  @override
  void initState() {
    super.initState();
    _suggestPrefix();
  }

  @override
  void dispose() {
    _username.dispose();
    _usernameFocus.dispose();
    _prefix.dispose();
    super.dispose();
  }

  /// Fills the field with a free prefix the admin can accept or overtype.
  /// Left empty when the suggestion fails: the server picks one on create.
  Future<void> _suggestPrefix({bool refresh = false}) async {
    if (refresh) ref.invalidate(suggestedBotPrefixProvider);
    try {
      final suggestion = await ref.read(suggestedBotPrefixProvider.future);
      if (mounted && _prefix.text.isEmpty) _prefix.text = suggestion;
    } on Object catch (error, stack) {
      api.AppLog.swallowed(
        api.LogTag.ui,
        'Could not suggest a bot prefix; leaving it empty',
        error,
        stack,
      );
      return;
    }
  }

  Future<void> _create() async {
    // A pending reveal is the only copy of the last bot's token, so a second create waits for it.
    if (ref.read(botSecretRevealProvider) != null) return;
    final username = _username.text.trim();
    if (username.isEmpty) {
      setState(() => _nameMissing = true);
      _usernameFocus.requestFocus();
      return;
    }
    final prefix = _prefix.text.trim();
    setState(() => _busy = true);
    api.NewBot? created;
    final container = ProviderScope.containerOf(context, listen: false);
    final client = container.read(apiProvider);
    var done = false;
    final guarded = await guard(
      whatFailed: 'create the bot',
      action: () async {
        done = await runWithAdminPassword(
          context,
          needed: holdsAdministrator(_permissions),
          title: 'Confirm with your password',
          description:
              'An Administrator bot keeps its power past any password change.',
          submitLabel: ActionLabels.createBot,
          whatFailed: 'create the bot',
          run: (password) async {
            created = await client.createBot(
              username,
              permissions: _permissions,
              discordRights: _discordRights,
              prefix: prefix.isEmpty ? null : prefix,
              password: password,
            );
          },
        );
      },
    );
    final ok = guarded && done;
    if (ok) {
      container.read(botSecretRevealProvider.notifier).state = created;
      container.invalidate(botsProvider);
    }
    if (!mounted) return;
    setState(() {
      _busy = false;
      if (ok) {
        _username.clear();
        _prefix.clear();
        _permissions = 0;
        _discordRights = const [];
      }
    });
    if (ok) await _suggestPrefix(refresh: true);
  }

  String _permissionsSummary() {
    final count =
        Perm.editable.where((e) => _permissions.hasPermission(e.$1)).length +
        _discordRights.length;
    return count == 0 ? 'None granted' : '$count granted';
  }

  List<Widget> _createFields() {
    return [
      LabeledField(
        label: 'Username',
        helper: 'Letters, digits, _ . and - only, up to 32 characters.',
        child: AppInput(
          maxLength: api.InputLimits.username,
          inputFormatters: [
            FilteringTextInputFormatter.allow(api.usernameCharacters),
          ],
          controller: _username,
          focusNode: _usernameFocus,
          errorText: _nameMissing ? 'Give the bot a username first.' : null,
          onChanged: (_) {
            if (_nameMissing) setState(() => _nameMissing = false);
          },
          autocorrect: false,
          semanticLabel: 'Bot username',
          onSubmitted: (_) => _busy ? null : _create(),
        ),
      ),
      LabeledField(
        label: 'Command prefix',
        helper:
            'Typed before a command; bots can share one while their commands '
            'differ.',
        child: AppInput(
          maxLength: api.InputLimits.botPrefix,
          inputFormatters: [FilteringTextInputFormatter.deny(RegExp(r'\s'))],
          controller: _prefix,
          autocorrect: false,
          mono: true,
          semanticLabel: 'Bot command prefix',
          onSubmitted: (_) => _busy ? null : _create(),
        ),
      ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final justCreated = ref.watch(botSecretRevealProvider);
    ref.listen(botSecretRevealProvider, (previous, next) {
      if (next != null && next != previous) _scrollToReveal();
    });

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (justCreated case final created?) _reveal(created),
        SettingsSectionCard(
          title: ActionLabels.createBot,
          children: [
            SettingsCardBlock(
              gap: AppSpacing.s12,
              children: [..._createFields()],
            ),
            SettingsDisclosure(
              title: 'Permissions',
              summary: _permissionsSummary(),
              children: [
                SettingsCardBlock(
                  gap: 0,
                  children: [
                    BotPermissionToggles(
                      value: _permissions,
                      onChanged: (v) => setState(() => _permissions = v),
                    ),
                    BotDiscordRights(
                      value: _discordRights,
                      onChanged: (v) => setState(() => _discordRights = v),
                    ),
                  ],
                ),
              ],
            ),
            SettingsCardBlock(
              gap: AppSpacing.s12,
              children: [
                Align(
                  alignment: Alignment.centerLeft,
                  child: AppButton(
                    label: ActionLabels.createBot,
                    variant: AppButtonVariant.primary,
                    onPressed: _busy || justCreated != null ? null : _create,
                  ),
                ),
                if (justCreated != null)
                  Text(
                    'Copy or dismiss the token above first.',
                    style: AppText.caption.copyWith(
                      color: Theme.of(
                        context,
                      ).extension<AppTokens>()!.textSecondary,
                    ),
                  ),
                if (actionError case final error?)
                  AppErrorState(message: error, onDismiss: clearActionError),
              ],
            ),
          ],
        ),
        const BotMemberListSection(),
        _list(canReissue: justCreated == null),
      ],
    );
  }

  /// Written the way it stands in for `https://discord.com`, without a slash.
  static String _address(Uri server) =>
      server.toString().replaceFirst(RegExp(r'/+$'), '');

  Widget _reveal(api.NewBot created) => SettingsSecretReveal(
    key: _revealKey,
    warning:
        'Copy ${created.bot.username}\'s token now, because it is shown only '
        'this once. If you lose it, choose Re-issue token in the bot\'s menu.',
    value: created.token,
    valueSemanticsLabel: 'Bot token for ${created.bot.username}',
    copyLabel: 'Copy token',
    extraCopyLabel: 'Copy env block',
    extraCopyValue: botEnvBlock(
      url: ref.read(serverUrlProvider),
      token: created.token,
    ),
    label: created.discordToken == null ? null : 'For a slim-m bot',
    twin: switch (created.discordToken) {
      null => null,
      final token => SettingsSecretTwin(
        label: 'For a bot written for Discord',
        value: token,
        valueSemanticsLabel: 'Discord-style token for ${created.bot.username}',
        copyLabel: 'Copy Discord token',
        beside: (
          label: 'Address, instead of https://discord.com',
          value: _address(ref.read(serverUrlProvider)),
          copyLabel: 'Copy address',
        ),
      ),
    },
    onDismiss: () => ref.read(botSecretRevealProvider.notifier).state = null,
  );

  Widget _list({required bool canReissue}) {
    final bots = ref.watch(botsProvider);
    return AppAsyncView<List<api.Bot>>(
      value: AppAsyncState(data: bots.valueOrNull, error: bots.error),
      center: false,
      errorMessage: 'Could not load the bots.',
      onRetry: () => ref.invalidate(botsProvider),
      data: (context, list) => SettingsSectionCard(
        title: 'Bots in this Space',
        children: [
          if (list.isEmpty)
            const SettingsEmptyState(
              icon: AppIcons.botAction,
              title: 'No bots yet.',
              detail: 'Create one above to give an integration an account.',
            )
          else
            for (final bot in list)
              BotRow(
                key: ValueKey(bot.userId),
                bot: bot,
                // A pending reveal is the only copy of that token.
                canReissue: canReissue,
              ),
        ],
      ),
    );
  }
}
