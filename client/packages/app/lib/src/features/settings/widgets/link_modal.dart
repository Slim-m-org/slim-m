// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The one dialog that links Discord, Slack or Steam: a dialog on a wide
/// window and a sheet on a narrow one. It walks through the browser visit,
/// takes a code where the page shows one instead, and says how it ended.
/// A link that comes back goes on in the open dialog, never in a second one.
library;

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../../discord_link_callback.dart' show LinkService;
import '../../../providers/app_lifecycle.dart';
import '../../../providers/app_lock_controller.dart';
import '../../../widgets/labeled_field.dart';
import '../../../widgets/launch_cover.dart';
import '../providers/link_finish.dart';
import '../providers/link_service.dart';
import '../providers/linked_accounts.dart';
import 'link_modal_parts.dart';
import 'link_service_mark.dart';

const _maxPasteChars = 128;

/// How long "linked" stays in sight before the dialog closes by itself.
const linkDoneShownFor = Duration(milliseconds: 1500);

/// Whether the app runs in a browser, which decides the button the hand-off
/// page offers it.
final linkOnWebProvider = Provider<bool>((ref) => kIsWeb);

/// The service whose dialog is up, so one answer never opens a second.
final openLinkModalProvider = StateProvider<LinkService?>((ref) => null);

/// Shows the dialog of [service]; [start] also opens its sign-in page. Closing
/// it ends the attempt, and an answer that arrives later opens it again. The
/// dialog releases its own claim, since a torn-down tree never returns here.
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
  late final StateController<LinkService?> _open;
  late final LinkStatusController _status;

  LinkService get _service => widget.service;

  @override
  void initState() {
    super.initState();
    _open = ref.read(openLinkModalProvider.notifier);
    _status = ref.read(_service.status.notifier);
    final status = ref.read(_service.status);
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
    final open = _open;
    final status = _status;
    // Deferred: no provider may be written while the tree comes down.
    scheduleMicrotask(() {
      status.close();
      if (open.mounted) open.state = null;
    });
    super.dispose();
  }

  /// The countdown runs only while somebody can see the answer.
  void _closeSoon(bool inSight) {
    if (!inSight) {
      _closing?.cancel();
      _closing = null;
      return;
    }
    _closing ??= Timer(linkDoneShownFor, () {
      if (mounted) dismissAppSheet<void>(context);
    });
  }

  void _start() {
    setState(() => _failure = null);
    final container = ProviderScope.containerOf(context, listen: false);
    unawaited(startLink(container, _service));
  }

  void _reopen() {
    final container = ProviderScope.containerOf(context, listen: false);
    unawaited(openLinkPage(container, _service));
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
      // The server has no app for this service after all.
      if (next is LinkIdle) dismissAppSheet<void>(context);
    });
    // Linked elsewhere, such as in the tab "Open in web" made.
    ref.listen(myLinkedAccountsProvider, (_, next) {
      final has = next.valueOrNull?.any((l) => l.provider == _service.name);
      final status = ref.read(_service.status);
      if (has == true && (status is LinkWaiting || status is LinkExpired)) {
        ref.read(_service.status.notifier).set(const LinkDone());
      }
    });
    final status = ref.watch(_service.status);
    final locked = ref.watch(appLockControllerProvider);
    final visible = ref.watch(appVisibleProvider);
    final covered = LaunchCovered.of(context);
    _closeSoon(status is LinkDone && visible && !locked && !covered);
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
            LinkDone() => [LinkProgress('${_service.label} is linked.')],
            LinkFinishing() => const [LinkProgress('Finishing...', busy: true)],
            // A pasted code on its way.
            _ when _busy => const [LinkProgress('Finishing...', busy: true)],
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
    // Not the button's own words (open_buttons.rs): the page of an older server has others.
    final handBack = ref.watch(linkOnWebProvider)
        ? 'the web version'
        : 'the app';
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
        LinkStep(
          1,
          switch (status) {
            LinkStarting() => 'Opening ${_service.label}...',
            LinkWaiting(failedToOpen: true) => 'The browser did not open.',
            _ => 'Sign in on the page that just opened.',
          },
          failed: status is LinkWaiting && status.failedToOpen,
          action: AppButton(
            label: 'Open the page again',
            size: AppButtonSize.sm,
            variant: AppButtonVariant.secondary,
            disabled: status is! LinkWaiting,
            onPressed: _reopen,
          ),
        ),
        LinkStep(2, 'Press the button there that opens $handBack.'),
      ],
      const SizedBox(height: AppSpacing.s12),
      Divider(height: 1, color: tokens.borderSubtle),
      const SizedBox(height: AppSpacing.s12),
      LabeledField(
        label: 'Code from the page',
        helper: 'If that button does nothing, paste the code from the page.',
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
        label: 'Link',
        semanticLabel: 'Link with this code',
        variant: AppButtonVariant.primary,
        full: true,
        onPressed: () => unawaited(_submit()),
      ),
      const SizedBox(height: AppSpacing.s8),
      AppButton(
        label: 'Cancel',
        variant: AppButtonVariant.ghost,
        full: true,
        onPressed: () => dismissAppSheet<void>(context),
      ),
    ];
  }
}
