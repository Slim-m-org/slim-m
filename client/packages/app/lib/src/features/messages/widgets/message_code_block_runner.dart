// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A fenced code block plus its optional "Run" affordance and, once run, its
/// output rendered inline below - notebook-style, monospace, clearly
/// delimited from the code above it.
///
/// The affordance itself is driven entirely by [codeBlockRunnerProvider] and
/// [matchCodeBlockRunner]: this file has no notion of what running code
/// means, only of "match this block's own language tag to a discovered
/// runner, then run whatever (module_id, command) that runner named" - see
/// docs/decisions/0021-modules-and-the-dock.md's module-agnostic principle.
///
/// Output is shared when the block has a [messageId]: Run posts to
/// `runCodeBlock`, which stores the result against `(messageId, blockIndex)`
/// and broadcasts it, so everyone viewing the message sees the latest run
/// inline (read here from [messageExtrasProvider]) without rerunning it - a
/// long job runs once for all. Without a [messageId] (a forwarded body, a
/// test) it falls back to the old per-viewer ephemeral run.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart';

import '../../modules/providers/code_block_runner.dart';
import '../providers/message_extras.dart';
import '../../../providers/providers.dart';
import '../../../widgets/code_hidden_characters.dart';
import 'message_code_lexer.dart';
import '../../modules/widgets/module_command_output.dart';
import '../../../widgets/run_guarded.dart';
import '../../../widgets/copy_with_notice.dart';
import '../../../providers/toasts.dart';
import '../../modules/providers/module_actions.dart';

class MessageCodeBlockRunner extends ConsumerStatefulWidget {
  const MessageCodeBlockRunner({
    super.key,
    required this.language,
    required this.code,
    this.messageId,
    this.blockIndex = 0,
    this.runnable = true,
  });

  final String? language;
  final String code;

  /// The message this block is in, so its Run result is shared. Null leaves
  /// the run ephemeral and per-viewer - see the file doc comment.
  final String? messageId;
  final int blockIndex;

  /// False where the block is only shown, so no Run action is offered.
  final bool runnable;

  @override
  ConsumerState<MessageCodeBlockRunner> createState() =>
      _MessageCodeBlockRunnerState();
}

/// Blocks longer than this fold by default - long enough that an ordinary
/// snippet is never touched, short enough that a file-sized paste does not
/// take over the transcript.
const _collapseAfterLines = 12;

class _MessageCodeBlockRunnerState extends ConsumerState<MessageCodeBlockRunner>
    with GuardedActionState<MessageCodeBlockRunner> {
  bool _running = false;

  /// Only used for the ephemeral (no [messageId]) path; a shared run is read
  /// from [messageExtrasProvider] instead of held here.
  api.RunModuleCommandResult? _ephemeralResult;

  bool get _shared => widget.messageId != null;

  Future<void> _run(api.CodeBlockRunner runner) async {
    setState(() {
      _running = true;
      if (!_shared) _ephemeralResult = null;
    });
    api.RunModuleCommandResult? result;
    final ok = await guard(
      whatFailed: 'run this code block',
      action: () async {
        if (_shared) {
          final shared = await ref
              .read(moduleActionsProvider)
              .runCodeBlock(
                messageId: widget.messageId!,
                blockIndex: widget.blockIndex,
                moduleId: runner.moduleId,
                command: runner.command,
                input: widget.code,
              );
          if (!mounted) return;
          ref
              .read(messageExtrasProvider.notifier)
              .applyCodeRun(
                widget.messageId!,
                api.CodeRun(
                  blockIndex: widget.blockIndex,
                  moduleId: runner.moduleId,
                  command: runner.command,
                  ok: shared.ok,
                  output: (shared.ok ? shared.output : shared.error) ?? '',
                  ranBy: ref.read(sessionProvider).tokens?.userId,
                  ranAt: DateTime.now().millisecondsSinceEpoch,
                ),
              );
        } else {
          result = await ref
              .read(moduleActionsProvider)
              .runModuleCommand(
                moduleId: runner.moduleId,
                command: runner.command,
                input: widget.code,
              );
        }
      },
    );
    if (!mounted) return;
    setState(() {
      _running = false;
      if (ok && !_shared) _ephemeralResult = result;
    });
  }

  api.CodeRun? _sharedRun() {
    final messageId = widget.messageId;
    if (messageId == null) return null;
    final runs =
        ref.watch(
          messageExtrasProvider.select((m) => m[messageId]?.codeRuns),
        ) ??
        const <api.CodeRun>[];
    for (final run in runs) {
      if (run.blockIndex == widget.blockIndex) return run;
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final runners = ref.watch(codeBlockRunnerProvider).valueOrNull ?? const [];
    final runner = widget.runnable
        ? matchCodeBlockRunner(runners, widget.language)
        : null;
    final hidden = hasHiddenCodeCharacters(widget.code);
    final sharedRun = _shared ? _sharedRun() : null;
    final result = _shared
        ? (sharedRun == null ? null : _asResult(sharedRun))
        : _ephemeralResult;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        AppCodeBlock(
          language: widget.language,
          lines: hidden
              ? revealHiddenCodeCharacters(
                  lexCodeBlock(widget.code, widget.language),
                )
              : lexCodeBlock(widget.code, widget.language),
          notice: hidden ? const _HiddenCharactersNotice() : null,
          // A long paste folds so it does not eat the transcript; the header (and its Run) stays, so it can be run without expanding.
          collapseAfterLines: _collapseAfterLines,
          // Shown without a hover, so a phone has it too.
          action: hidden
              ? null
              : Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    _CopyAction(code: widget.code),
                    if (runner != null)
                      _RunAction(
                        running: _running,
                        runner: runner,
                        onPressed: () => _run(runner),
                      ),
                  ],
                ),
        ),
        if (actionError != null) ...[
          const SizedBox(height: AppSpacing.s4),
          AppErrorState(message: actionError!, onDismiss: clearActionError),
        ],
        if (result != null) ...[
          const SizedBox(height: AppSpacing.s4),
          ModuleCommandOutput(
            result: result,
            moduleId: runner?.moduleId,
            command: runner?.command,
            messageId: widget.messageId,
            blockIndex: widget.blockIndex,
          ),
        ],
      ],
    );
  }

  /// A [CodeRun]'s single `output` is the module's output when it succeeded,
  /// or its error otherwise - the same split [ModuleCommandOutput] renders.
  static api.RunModuleCommandResult _asResult(api.CodeRun run) =>
      api.RunModuleCommandResult(
        ok: run.ok,
        output: run.ok ? run.output : null,
        error: run.ok ? null : run.output,
      );
}

/// Shown above a block that hides characters, in words and an icon so it
/// reads without colour.
class _HiddenCharactersNotice extends StatelessWidget {
  const _HiddenCharactersNotice();

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.s12,
        vertical: AppSpacing.s8,
      ),
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: tokens.borderSubtle)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(
            AppIcons.warning,
            size: AppSizes.icon16,
            color: tokens.dangerText,
          ),
          const SizedBox(width: AppSpacing.s8),
          Expanded(
            child: Text(
              'This block contains hidden characters, shown in place as '
              '<U+XXXX>. It cannot be run.',
              style: AppText.micro.copyWith(color: tokens.dangerText),
            ),
          ),
        ],
      ),
    );
  }
}

class _CopyAction extends ConsumerWidget {
  const _CopyAction({required this.code});

  final String code;

  @override
  Widget build(BuildContext context, WidgetRef ref) => AppIconButton(
    icon: AppIcons.copy,
    semanticLabel: 'Copy code',
    tooltip: 'Copy code',
    size: AppIconButtonSize.sm,
    onPressed: () => unawaited(
      copyWithNotice(ref.read(toastsProvider.notifier), code, 'Code copied.'),
    ),
  );
}

/// The header's action slot while idle, or a spinner while a run is in
/// flight - never both, and never a second tap mid-flight since the icon
/// button itself is gone until [running] clears.
///
/// Names the module it will hand the block to, because a runner that
/// declares no language is a wildcard and claims *every* fenced block (see
/// `matchCodeBlockRunner`). The owner fenced a block as `python`, pressed
/// the Run this app offered, and got `ReferenceError: print is not defined`
/// back from a JavaScript engine. Nothing before the press said which
/// runtime was about to see it. Saying so is not the whole answer - a
/// module that only runs one language should declare it, which is the
/// module's own manifest rather than this app's business - but it is the
/// half this app owns.
class _RunAction extends StatelessWidget {
  const _RunAction({
    required this.running,
    required this.runner,
    required this.onPressed,
  });

  final bool running;
  final api.CodeBlockRunner runner;
  final VoidCallback onPressed;

  /// "Run with code-exec" rather than a bare "Run code".
  String get _label => 'Run with ${runner.moduleId}';

  @override
  Widget build(BuildContext context) => running
      ? const AppSpinner(size: AppSpinnerSize.md)
      : AppIconButton(
          icon: AppIcons.runCode,
          semanticLabel: _label,
          tooltip: _label,
          size: AppIconButtonSize.sm,
          onPressed: onPressed,
        );
}
