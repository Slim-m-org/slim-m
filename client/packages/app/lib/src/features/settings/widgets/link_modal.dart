// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The one dialog that links Discord, Slack or Steam: a dialog on a wide
/// window and a sheet on a narrow one. It walks through the browser visit,
/// takes a code where the page shows one instead, and says how it ended.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../../discord_link_callback.dart' show LinkService;
import '../../../widgets/labeled_field.dart';
import '../providers/link_finish.dart';
import '../providers/link_service.dart';
import '../providers/linked_accounts.dart';
import 'link_service_mark.dart';

const _maxPasteChars = 128;

/// How long "linked" stays up before the dialog closes by itself.
const linkDoneShownFor = Duration(milliseconds: 1500);

/// The service whose dialog is up, so one answer never opens a second.
final openLinkModalProvider = StateProvider<LinkService?>((ref) => null);

/// Shows the dialog of [service]; [start] also opens its sign-in page. Closing
/// it ends the attempt, and an answer that arrives later opens it again.
Future<void> showLinkModal(
  BuildContext context,
  LinkService service, {
  bool start = false,
}) async {
  final container = ProviderScope.containerOf(context, listen: false);
  final open = container.read(openLinkModalProvider.notifier);
  if (open.state != null) return;
  open.state = service;
  if (start) unawaited(startLink(container, service));
  await showAppSheet<void>(
    context,
    semanticLabel: 'Link ${service.label}',
    builder: (_) => _LinkModal(service),
  );
  container.read(service.status.notifier).close();
  open.state = null;
}

class _LinkModal extends ConsumerStatefulWidget {
  const _LinkModal(this.service);

  final LinkService service;

  @override
  ConsumerState<_LinkModal> createState() => _LinkModalState();
}

class _LinkModalState extends ConsumerState<_LinkModal> {
  final _code = TextEditingController();
  Timer? _closing;
  bool _busy = false;
  LinkFailure? _failure;

  LinkService get _service => widget.service;

  @override
  void initState() {
    super.initState();
    final status = ref.read(_service.status);
    if (status is LinkDone) _closeSoon();
    // A server without an app for it can answer before the first frame.
    if (status is LinkIdle) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) dismissAppSheet<void>(context);
      });
    }
  }

  @override
  void dispose() {
    _closing?.cancel();
    _code.dispose();
    super.dispose();
  }

  void _closeSoon() {
    _closing ??= Timer(linkDoneShownFor, () {
      if (mounted) dismissAppSheet<void>(context);
    });
  }

  void _start() {
    setState(() => _failure = null);
    final container = ProviderScope.containerOf(context, listen: false);
    unawaited(startLink(container, _service));
  }

  Future<void> _paste() async {
    final text = (await Clipboard.getData(Clipboard.kTextPlain))?.text?.trim();
    if (!mounted || text == null || text.isEmpty) return;
    setState(() {
      _code.text = text;
      _failure = null;
    });
  }

  Future<void> _submit() async {
    if (_busy) return;
    final finisher = ref.read(_service.finisher);
    setState(() {
      _busy = true;
      _failure = null;
    });
    final failure = await finisher.complete(_code.text);
    if (!mounted) return;
    setState(() {
      _busy = false;
      _failure = failure;
    });
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(_service.status, (_, next) {
      if (next is LinkDone) _closeSoon();
      // The server has no app for this service after all.
      if (next is LinkIdle) dismissAppSheet<void>(context);
    });
    // Linked elsewhere, such as in the tab "Open in browser" made.
    ref.listen(myLinkedAccountsProvider, (_, next) {
      final has = next.valueOrNull?.any((l) => l.provider == _service.name);
      final status = ref.read(_service.status);
      if (has == true && (status is LinkWaiting || status is LinkExpired)) {
        ref.read(_service.status.notifier).set(const LinkDone());
      }
    });
    final status = ref.watch(_service.status);
    return Padding(
      key: ValueKey('link-modal-${_service.name}'),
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
          AppSheetHeader(
            'Link ${_service.label}',
            leading: LinkServiceMark(_service),
            padding: const EdgeInsets.only(bottom: AppSpacing.s16),
          ),
          ...switch (status) {
            LinkDone() => [_Progress('${_service.label} is linked.')],
            LinkFinishing() => const [_Progress('Finishing...', busy: true)],
            _ => _steps(status),
          },
        ],
      ),
    );
  }

  List<Widget> _steps(LinkStatus status) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final problem = switch (status) {
      LinkFailed(:final message) => message,
      LinkExpired() => 'The sign-in page is too old now.',
      _ => null,
    };
    final codeError = _failure != null && _failure!.aboutCode
        ? _failure!.message
        : null;
    return [
      if (problem != null)
        AppErrorState(
          message: problem,
          onRetry: _start,
          retryLabel: 'Start again',
        )
      else ...[
        _Step(
          1,
          status is LinkStarting
              ? 'Opening ${_service.label}...'
              : 'Sign in on the page that just opened.',
          action: AppButton(
            label: 'Open the page again',
            size: AppButtonSize.sm,
            variant: AppButtonVariant.secondary,
            disabled: status is LinkStarting,
            onPressed: _start,
          ),
        ),
        const _Step(2, 'Come back here. Linking finishes by itself.'),
      ],
      const SizedBox(height: AppSpacing.s12),
      Divider(height: 1, color: tokens.borderSubtle),
      const SizedBox(height: AppSpacing.s12),
      LabeledField(
        label: 'Code from the page',
        helper: 'Only needed if the page shows a code instead.',
        child: AppInput(
          key: ValueKey('link-code-field-${_service.name}'),
          controller: _code,
          maxLength: _maxPasteChars,
          counterNearLimit: false,
          autocorrect: false,
          mono: true,
          semanticLabel: '${_service.label} link code',
          errorText: codeError,
          onChanged: (_) {
            if (codeError != null) setState(() => _failure = null);
          },
          onSubmitted: (_) => unawaited(_submit()),
          trailing: AppIconButton(
            icon: AppIcons.clipboardPaste,
            semanticLabel: 'Paste the code',
            tooltip: 'Paste',
            onPressed: () => unawaited(_paste()),
          ),
        ),
      ),
      if (_failure case final failure? when !failure.aboutCode) ...[
        const SizedBox(height: AppSpacing.s8),
        AppErrorState(message: failure.message),
      ],
      const SizedBox(height: AppSpacing.s12),
      AppButton(
        label: _busy ? 'Linking...' : 'Link',
        semanticLabel: 'Link with this code',
        variant: AppButtonVariant.primary,
        full: true,
        disabled: _busy,
        onPressed: () => unawaited(_submit()),
      ),
    ];
  }
}

class _Step extends StatelessWidget {
  const _Step(this.number, this.text, {this.action});

  final int number;
  final String text;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final style = AppText.body.copyWith(color: tokens.textPrimary);
    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpacing.s8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: AppSizes.icon20,
            child: Text('$number.', style: style),
          ),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(text, style: style),
                if (action case final action?) ...[
                  const SizedBox(height: AppSpacing.s4),
                  action,
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _Progress extends StatelessWidget {
  const _Progress(this.text, {this.busy = false});

  final String text;
  final bool busy;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    return Semantics(
      liveRegion: true,
      container: true,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(vertical: AppSpacing.s16),
            child: busy
                ? const LinearProgressIndicator()
                : Icon(AppIcons.check, color: tokens.accent),
          ),
          Text(
            text,
            textAlign: TextAlign.center,
            style: AppText.body.copyWith(color: tokens.textPrimary),
          ),
        ],
      ),
    );
  }
}
