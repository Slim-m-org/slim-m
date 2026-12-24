// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A command's options as a small form with a submit, `showAppSheet`
/// (docs/design/desktop-vs-mobile.md rule 4). A command with subcommands
/// shows those first, in the same sheet. See docs/discord-compat/client-commands.md.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart';

import '../../members/widgets/user_avatar.dart';
import '../providers/app_command_draft.dart';
import '../providers/app_command_runs.dart';
import 'app_command_option_field.dart';

Future<void> showAppCommandSheet(
  BuildContext context, {
  required String channelId,
  required api.AppCommand command,
}) => showAppSheet<void>(
  context,
  scrolls: true,
  semanticLabel: 'Options for /${command.name}',
  builder: (context) =>
      _AppCommandSheet(channelId: channelId, command: command),
);

class _AppCommandSheet extends ConsumerStatefulWidget {
  const _AppCommandSheet({required this.channelId, required this.command});

  final String channelId;
  final api.AppCommand command;

  @override
  ConsumerState<_AppCommandSheet> createState() => _AppCommandSheetState();
}

class _AppCommandSheetState extends ConsumerState<_AppCommandSheet> {
  late var _draft = AppCommandDraft(widget.command);
  bool _busy = false;
  String? _refused;

  bool get _canRun => _draft.isReady && !_draft.needsFile && !_busy;

  Future<void> _run() async {
    if (!_canRun) return;
    setState(() {
      _busy = true;
      _refused = null;
    });
    final refused = await ref
        .read(appCommandRunsProvider.notifier)
        .runFromForm(
          AppCommandCall(
            channelId: widget.channelId,
            command: widget.command,
            name: _draft.name,
            options: _draft.values(),
          ),
        );
    if (!mounted) return;
    if (refused == null) {
      Navigator.of(context).pop();
      return;
    }
    setState(() {
      _busy = false;
      _refused = refused;
    });
  }

  void _show(AppCommandDraft draft) => setState(() {
    _draft = draft;
    _refused = null;
  });

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(
      AppSpacing.s16,
      0,
      AppSpacing.s16,
      AppSpacing.s16,
    ),
    child: Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _header(),
        const SizedBox(height: AppSpacing.s16),
        if (_draft.branches.isNotEmpty) _branches() else ..._form(),
      ],
    ),
  );

  Widget _header() {
    final command = widget.command;
    final description = _draft.description;
    final leave = _busy ? null : () => _show(_draft.leave());
    return AppSheetHeader(
      '/${_draft.name}',
      caption: [
        command.botDisplayName,
        if (description.isNotEmpty) description,
      ].join(' \u00B7 '),
      padding: EdgeInsets.zero,
      leading: _draft.path.isEmpty
          ? UserAvatar(
              userId: command.botUserId,
              name: command.botDisplayName,
              size: AppAvatarSize.s36,
            )
          : AppIconButton(
              icon: AppIcons.back,
              semanticLabel: 'Back',
              tooltip: 'Back',
              onPressed: leave,
            ),
    );
  }

  Widget _branches() => Flexible(
    child: SingleChildScrollView(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final branch in _draft.branches)
            AppListRow(
              label: branch.name,
              subtitle: branch.description.isEmpty ? null : branch.description,
              trailing: const Icon(
                AppIcons.chevronRight,
                size: AppSizes.icon16,
              ),
              onTap: () => _show(_draft.enter(branch)),
            ),
        ],
      ),
    ),
  );

  List<Widget> _form() {
    final fields = _draft.fields;
    return [
      if (fields.isNotEmpty)
        Flexible(
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              spacing: AppSpacing.s16,
              children: [
                for (final (index, option) in fields.indexed)
                  AppCommandOptionField(
                    // Two subcommands may each have an option of one name.
                    key: ValueKey('${_draft.name} ${option.name}'),
                    option: option,
                    draft: _draft,
                    channelId: widget.channelId,
                    enabled: !_busy,
                    // On touch the keyboard would cover the fields before they are read.
                    autofocus: index == 0 && !AppTouchTargets.of(context),
                    onChanged: (entry) =>
                        _show(_draft.fill(option.name, entry)),
                    onSubmitted: () => unawaited(_run()),
                  ),
              ],
            ),
          ),
        ),
      if (_draft.needsFile) ...[
        const SizedBox(height: AppSpacing.s16),
        const AppCallout(
          tone: AppCalloutTone.info,
          child: Text('This command needs a file, so it cannot run here yet.'),
        ),
      ] else if (widget.command.offline) ...[
        const SizedBox(height: AppSpacing.s16),
        AppCallout(
          child: Text(
            '${widget.command.botDisplayName} is offline, so this may not run.',
          ),
        ),
      ],
      if (_refused case final refused?) ...[
        const SizedBox(height: AppSpacing.s16),
        AppErrorState(
          message: refused,
          onDismiss: () => setState(() => _refused = null),
        ),
      ],
      const SizedBox(height: AppSpacing.s16),
      AppButton(
        label: 'Run',
        variant: AppButtonVariant.primary,
        full: true,
        busy: _busy,
        disabled: !_canRun && !_busy,
        onPressed: () => unawaited(_run()),
      ),
    ];
  }
}
