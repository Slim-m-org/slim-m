// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Creating a bot: one of slim-m's own or any other program, its name, its
/// prefix and what it may do. The token goes to the Bots pane, which shows it once.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart';

import '../../../../action_labels.dart';
import '../../../../permissions.dart';
import '../../../../providers/admin_providers.dart';
import '../../../../providers/providers.dart';
import '../../../../widgets/labeled_field.dart';
import '../../../../widgets/run_guarded.dart';
import '../../../members/widgets/bot_discord_rights.dart';
import '../../../members/widgets/bot_permission_toggles.dart';
import '../../providers/bot_compose_file.dart';
import '../../providers/ready_bots.dart';
import '../../providers/secret_reveal.dart';
import '../../widgets/admin_token_password.dart';
import '../../widgets/ready_bot_fields.dart';
import '../../widgets/settings_create_button.dart';
import '../../widgets/settings_disclosure.dart';
import '../../widgets/settings_info_line.dart';
import '../../widgets/settings_segmented_block.dart';
import 'bot_token_card.dart';

/// The Bots pane's one create button, in its title bar.
class BotCreateButton extends ConsumerWidget {
  const BotCreateButton({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) => SettingsCreateButton(
    label: ActionLabels.createBot,
    // A pending reveal is the only copy of the last bot's token, so a second create waits for it.
    onPressed: ref.watch(botSecretRevealProvider) == null
        ? () => unawaited(showCreateBotSheet(context))
        : null,
  );
}

Future<void> showCreateBotSheet(BuildContext context) => showAppSheet<void>(
  context,
  scrolls: true,
  builder: (_) => const _CreateBotSheet(),
);

class _CreateBotSheet extends ConsumerStatefulWidget {
  const _CreateBotSheet();

  @override
  ConsumerState<_CreateBotSheet> createState() => _CreateBotSheetState();
}

class _CreateBotSheetState extends ConsumerState<_CreateBotSheet>
    with GuardedActionState<_CreateBotSheet> {
  final _username = TextEditingController();
  final _prefix = TextEditingController();
  final _usernameFocus = FocusNode();
  bool _nameMissing = false;
  bool _busy = false;

  /// The bot's managed-role grant. Defaults to none.
  int _permissions = 0;
  List<String> _discordRights = const [];

  /// Null until somebody picks a side of the form.
  bool? _ownProgram;

  /// The one of slim-m's own bots the form is for.
  ReadyBot? _ready;
  Map<String, String> _settings = const {};
  bool _settingsMissing = false;

  @override
  void initState() {
    super.initState();
    unawaited(_suggestPrefix());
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
  Future<void> _suggestPrefix() async {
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
    }
  }

  /// Empties the form, or fills in what [bot] is called and may do.
  void _fillIn(ReadyBot? bot) {
    final mine = ref.read(myPermissionsProvider);
    setState(() {
      _ready = bot;
      _settings = const {};
      _settingsMissing = _nameMissing = false;
      _username.text = bot?.id ?? '';
      _permissions = (bot?.permissions ?? 0) & mine;
      _discordRights = const [];
    });
  }

  Future<void> _create() async {
    if (_busy) return;
    final username = _username.text.trim();
    if (username.isEmpty) {
      setState(() => _nameMissing = true);
      _usernameFocus.requestFocus();
      return;
    }
    final ready = _ready;
    final settings = _settings;
    if (ready != null && ready.lacks(settings)) {
      setState(() => _settingsMissing = true);
      return;
    }
    setState(() => _busy = true);
    clearActionError();
    final container = ProviderScope.containerOf(context, listen: false);
    final created = await _send(container, username);
    if (created != null) {
      container.read(botSecretRevealProvider.notifier).state = BotReveal(
        created,
        ready: ready,
        settings: settings,
      );
      container
        ..invalidate(botsProvider)
        ..invalidate(suggestedBotPrefixProvider);
    }
    if (!mounted) return;
    if (created != null) return dismissAppSheet<void>(context);
    setState(() => _busy = false);
  }

  /// Null when it failed, or when the password was not given.
  Future<api.NewBot?> _send(ProviderContainer container, String name) async {
    api.NewBot? created;
    final ready = _ready;
    final prefix = _prefix.text.trim();
    final client = container.read(apiProvider);
    await guard(
      whatFailed: 'create the bot',
      action: () => runWithAdminPassword(
        context,
        needed: holdsAdministrator(_permissions),
        title: 'Confirm with your password',
        description:
            'An Administrator bot keeps its power past any password change.',
        submitLabel: ActionLabels.createBot,
        whatFailed: 'create the bot',
        run: (password) async {
          created = await client.createBot(
            name,
            displayName: name == ready?.id ? ready?.name : null,
            permissions: _permissions,
            discordRights: _discordRights,
            prefix: prefix.isEmpty ? null : prefix,
            password: password,
          );
        },
      ),
    );
    return created;
  }

  String _permissionsSummary() {
    final count =
        Perm.editable.where((e) => _permissions.hasPermission(e.$1)).length +
        _discordRights.length;
    return count == 0 ? 'None granted' : '$count granted';
  }

  /// The choice of what the bot is, and for one of slim-m's own which.
  List<Widget> _kind(List<ReadyBot> bots, {required bool own}) => [
    SettingsSegmentedBlock(
      semanticLabel: 'Kind of bot',
      labels: const ['Ready-made', 'Your own'],
      selectedIndex: own ? 1 : 0,
      onSelected: (index) {
        if ((index == 1) == own) return;
        _ownProgram = index == 1;
        _fillIn(null);
      },
    ),
    if (!own)
      if (_canHost)
        ReadyBotRow(
          label: 'Bot',
          bots: bots,
          value: _ready,
          description: _ready?.summary,
          onChanged: _fillIn,
        )
      else
        const SettingsInfoLine(
          'These bots need https. Open this Space at its https address.',
          warn: true,
        ),
  ];

  bool get _canHost => botHostAddress(ref.watch(serverUrlProvider)) != null;

  /// Names what one of our own bots gets, because nobody ticked it by hand.
  Widget? _given() {
    final labels = [
      for (final (bit, label) in Perm.editable)
        if (_permissions.hasPermission(bit)) label,
    ];
    return labels.isEmpty
        ? null
        : SettingsInfoLine('It gets: ${joinLabels(labels)}.');
  }

  /// What [bot] asks for beyond the rights of whoever adds it.
  Widget? _outOfReach(ReadyBot bot) {
    final mine = ref.watch(myPermissionsProvider);
    final labels = [
      for (final (bit, label) in Perm.editable)
        if (bot.permissions.hasPermission(bit) && !mine.hasPermission(bit))
          label,
    ];
    if (labels.isEmpty) return null;
    return SettingsInfoLine(
      'You cannot give it: ${joinLabels(labels)}.',
      warn: true,
    );
  }

  static const _side = EdgeInsets.symmetric(horizontal: AppSpacing.s16);

  @override
  Widget build(BuildContext context) {
    final bots = ref.watch(readyBotsProvider);
    final unread = bots.valueOrNull?.isEmpty ?? false;
    final own = unread || (_ownProgram ?? !_canHost);
    final hasForm = own || _ready != null;
    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpacing.s16),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const AppSheetHeader(ActionLabels.createBot),
          Flexible(
            child: SingleChildScrollView(
              child: AppStrongLabelScope(
                child: AppCardRowScope(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (!unread)
                        ..._kind(bots.valueOrNull ?? const [], own: own),
                      if (hasForm) ..._form(),
                    ],
                  ),
                ),
              ),
            ),
          ),
          const SizedBox(height: AppSpacing.s12),
          if (actionError case final error?)
            Padding(
              padding: _side.copyWith(bottom: AppSpacing.s12),
              child: AppErrorState(message: error, onDismiss: clearActionError),
            ),
          Padding(
            padding: _side,
            child: AppButton(
              label: _busy ? 'Creating...' : ActionLabels.createBot,
              variant: AppButtonVariant.primary,
              full: true,
              disabled: _busy || !hasForm,
              onPressed: _create,
            ),
          ),
        ],
      ),
    );
  }

  List<Widget> _form() => [
    if (_ready != null) const SizedBox(height: AppSpacing.s8),
    Padding(padding: _side, child: _fields()),
    const SizedBox(height: AppSpacing.s8),
    if (_ready case final ready? when ready.settings.isNotEmpty)
      ReadyBotFields(
        bot: ready,
        values: _settings,
        showMissing: _settingsMissing,
        isRuled: false,
        onChanged: (name, value) =>
            setState(() => _settings = {..._settings, name: value}),
      ),
    if (_ready case final ready?) ...[?_given(), ?_outOfReach(ready)],
    _permissionsFold(),
  ];

  Widget _fields() => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    spacing: AppSpacing.s12,
    children: [
      LabeledField(
        label: 'Username',
        helper: 'Letters, digits, _ . and - only.',
        child: AppInput(
          maxLength: api.InputLimits.username,
          inputFormatters: [
            FilteringTextInputFormatter.allow(api.usernameCharacters),
          ],
          controller: _username,
          focusNode: _usernameFocus,
          // A bot picked from the list brings its name along.
          autofocus: _ready == null,
          errorText: _nameMissing ? 'Give the bot a username first.' : null,
          onChanged: (_) {
            if (_nameMissing) setState(() => _nameMissing = false);
          },
          autocorrect: false,
          semanticLabel: 'Bot username',
          onSubmitted: (_) => _create(),
        ),
      ),
      LabeledField(
        label: 'Command prefix',
        helper: 'Typed before a command.',
        child: AppInput(
          maxLength: api.InputLimits.botPrefix,
          inputFormatters: [FilteringTextInputFormatter.deny(RegExp(r'\s'))],
          controller: _prefix,
          autocorrect: false,
          mono: true,
          semanticLabel: 'Bot command prefix',
          onSubmitted: (_) => _create(),
        ),
      ),
    ],
  );

  Widget _permissionsFold() => SettingsDisclosure(
    title: 'Permissions',
    summary: _permissionsSummary(),
    children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(
          AppSpacing.s16,
          AppSpacing.s8,
          AppSpacing.s16,
          0,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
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
      ),
    ],
  );
}
