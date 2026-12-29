// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A running web app's page (decision 0149): an iframe on the web, a native
/// child view on the desktop runners, the system browser where neither can
/// load it. One mounted copy outlives the route it started on; only its
/// rectangle changes, because a frame moved in the tree would reload.
///
/// The page owns the keyboard, Escape included, so nothing here binds a key.
library;

import 'dart:async';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart';

import '../../../api_failure.dart';
import '../../../external_link.dart';
import '../../../providers/chrome_cover.dart';
import '../../../providers/providers.dart';
import '../../../providers/toasts.dart';
import '../../../routing/router.dart' show routerProvider;
import '../../messages/widgets/image_export.dart';
import '../../settings/providers/linked_accounts.dart'
    show externalUrlLauncherProvider;
import '../providers/running_game.dart';
import '../providers/web_app_host.dart';
import '../providers/web_app_picture.dart';
import '../providers/web_app_url.dart';
import '../providers/web_apps.dart';
import 'web_app_frame.dart';
import 'web_app_native_view.dart';
import 'web_app_save_sheet.dart';

enum _Phase { starting, frame, native, browser, failed }

/// The key a game's page is mounted under, so a test can find its one State.
Key runningGamePageKey(String channelId, String moduleId) =>
    ValueKey('running-game-page:$channelId:$moduleId');

class RunningGamePage extends ConsumerStatefulWidget {
  const RunningGamePage({
    super.key,
    required this.channelId,
    required this.moduleId,
    required this.onLeave,
    this.hidden = false,
    this.full = true,
    this.interacting = false,
    this.live,
  });

  final String channelId;
  final String moduleId;

  /// The page asked to close, or it cannot go on: its account or session went.
  final VoidCallback onLeave;

  /// Not on screen at all, as in the slim bar; the page is told it is hidden.
  final bool hidden;

  /// At full size, where showing the page gives it the keyboard; a small window leaves it with whoever has it.
  final bool full;

  /// The window is being dragged or resized, so the page must not take the pointer.
  final bool interacting;

  /// Set to whether the page is one a window can enlarge, which the browser hand-off is not.
  final ValueNotifier<bool>? live;

  @override
  ConsumerState<RunningGamePage> createState() => _RunningGamePageState();
}

class _RunningGamePageState extends ConsumerState<RunningGamePage> {
  late final ProviderContainer _account;
  late final WebAppSessionOpener _openSession;
  late final ExternalUrlLauncher _launcher;
  _Phase _phase = _Phase.starting;
  String? _url;
  String _failure = '';
  bool _loaded = false;
  bool _wasLive = false;
  int _attempt = 0;
  Timer? _seated;
  final _gone = ValueNotifier<bool>(false);
  late final WebAppPictures _pictures = WebAppPictures(
    confirm: _confirmPicture,
    write: _writePicture,
    onFailed: (offer) => _account
        .read(toastsProvider.notifier)
        .show(
          'Could not save ${offer.name}.',
          severity: AppToastSeverity.error,
        ),
  );

  @override
  void initState() {
    super.initState();
    _account = ProviderScope.containerOf(context, listen: false);
    _openSession = ref.read(webAppSessionOpenerProvider);
    _launcher = ref.read(externalUrlLauncherProvider);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(_start());
    });
  }

  @override
  void dispose() {
    _seated?.cancel();
    _gone.value = true;
    super.dispose();
  }

  void _leave() {
    if (mounted) widget.onLeave();
  }

  Future<bool> _confirmPicture(PictureOffer offer) async {
    // This page sits above the navigator, so the sheet is pushed by its own context.
    final navigator = _account
        .read(routerProvider)
        .routerDelegate
        .navigatorKey
        .currentContext;
    if (!mounted || navigator == null || !navigator.mounted) return false;
    final apps = _account.read(webAppsProvider(widget.channelId)).valueOrNull;
    final app = apps == null ? null : webAppOf(apps, widget.moduleId);
    // A framed page is above Flutter's drawing and would take the taps meant for the sheet.
    final covers = _account.read(pageCoversProvider.notifier);
    covers.state++;
    try {
      return await showWebAppSaveSheet(
        navigator,
        gameTitle: app?.title ?? 'This app',
        offer: offer,
        dismissed: _gone,
      );
    } finally {
      covers.state--;
    }
  }

  Future<bool> _writePicture(PictureOffer offer) async {
    final exporter = _account.read(imageExporterProvider);
    final toasts = _account.read(toastsProvider.notifier);
    final saved = await exporter.save(offer.png, filename: offer.name);
    if (saved) {
      toasts.show(
        exporter.savesToLibrary ? 'Saved to photos.' : 'Saved.',
        severity: AppToastSeverity.success,
      );
    }
    return saved;
  }

  void _fail(String words) => setState(() {
    _phase = _Phase.failed;
    _failure = words;
  });

  Future<void> _start() async {
    final attempt = ++_attempt;
    final server = ref.read(serverUrlProvider);
    final host = ref.read(webAppHostProvider);

    final dark = Theme.of(context).brightness == Brightness.dark;
    setState(() {
      _phase = _Phase.starting;
      _loaded = false;
    });
    if (await _roomIsFull()) {
      if (mounted && attempt == _attempt) _fail('This room is full right now.');
      return;
    }
    final api.WebAppSession session;
    try {
      session = await _openSession(widget.channelId, widget.moduleId);
    } on api.ApiException catch (e) {
      if (mounted && attempt == _attempt) _fail(_sessionFailure(e));
      return;
    }
    final url = webAppUrl(server: server, session: session, dark: dark);
    if (url == null) {
      if (mounted && attempt == _attempt) {
        _fail('This server address cannot open web apps.');
      }
      return;
    }
    final native = !kIsWeb && host != null && await host.probe();
    if (!mounted || attempt != _attempt) return;
    _url = url.toString();
    if (kIsWeb) {
      setState(() => _phase = _Phase.frame);
      _countSelf();
    } else if (native) {
      setState(() => _phase = _Phase.native);
    } else {
      await _toBrowser();
    }
  }

  /// Read fresh, so a launch that raced the last player in is told, not left on a blank page.
  Future<bool> _roomIsFull() async {
    try {
      final apps = await _account.refresh(
        webAppsProvider(widget.channelId).future,
      );
      final app = webAppOf(apps, widget.moduleId);
      if (app == null || app.playing < app.maxPlayers) return false;
      final me = _account.read(sessionProvider).tokens?.userId;
      return me == null || !app.players.contains(me);
    } on Object catch (e, st) {
      api.AppLog.swallowed(api.LogTag.net, 'Web app room check failed', e, st);
      return false;
    }
  }

  Future<void> _toBrowser() async {
    final url = _url;
    if (url == null) return;
    setState(() => _phase = _Phase.browser);
    await openExternalHttpUrl(url, launcher: _launcher);
  }

  static String _sessionFailure(api.ApiException e) => switch (e) {
    api.ForbiddenException(reason: null) => 'You cannot open this app here.',
    api.ForbiddenException() => describeApiFailure('open this app', e),
    api.NotFoundException() => 'This app is not available in this channel.',
    _ => 'Could not open this app.',
  };

  void _onEvent(WebAppEvent event) {
    if (!mounted || _phase != _Phase.native) return;
    switch (event) {
      case WebAppEvent.loaded:
        setState(() => _loaded = true);
        _countSelf();
      case WebAppEvent.failed:
        _fail('The page could not load.');
      case WebAppEvent.crashed:
        _fail('The page stopped working.');
      case WebAppEvent.left:
        _leave();
    }
  }

  /// The page takes its seat a moment after it loads, so the count is read again then.
  void _countSelf() {
    _seated?.cancel();
    _seated = Timer(
      webAppSeatSettles,
      () => ref.invalidate(webAppsProvider(widget.channelId)),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (!identical(ProviderScope.containerOf(context), _account)) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _leave());
    }
    ref.listen(webAppSessionOpenerProvider, (previous, next) {
      if (!identical(next, _openSession)) _leave();
    });
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final listing = ref.watch(webAppsProvider(widget.channelId));
    final apps = listing.valueOrNull;
    // A refresh that fails keeps the old list, so the failure itself says the channel is gone.
    final lost =
        listing.hasError &&
        (listing.error is api.ForbiddenException ||
            listing.error is api.NotFoundException);
    final removed = apps != null && webAppOf(apps, widget.moduleId) == null;
    final live = _phase == _Phase.native || _phase == _Phase.frame;
    if (live) _wasLive = true;
    if ((lost || removed) && _phase != _Phase.starting) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        if (_wasLive) {
          _leave();
        } else if (_phase != _Phase.failed) {
          _fail('This app is not available in this channel.');
        }
      });
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) widget.live?.value = live;
    });
    // Under a sheet or dialog the page draws nothing and takes nothing, so they show through.
    final covered = ref.watch(gameCoveredProvider);
    return IgnorePointer(
      ignoring: covered,
      child: ColoredBox(
        color: covered ? const Color(0x00000000) : tokens.surfaceBase,
        child: _body(tokens, covered),
      ),
    );
  }

  Widget _body(AppTokens tokens, bool covered) => switch (_phase) {
    _Phase.starting => const Center(child: AppSpinner(size: AppSpinnerSize.md)),
    _Phase.frame => WebAppFrame(
      url: _url!,
      blocked: ref.watch(appChromeCoversPageProvider) || widget.interacting,
      covered: covered,
      hidden: widget.hidden,
      takesKeyboard: widget.full,
      onNavigated: () => _fail('The page tried to leave the app.'),
      onLeave: _leave,
      onPageMessage: _pictures.handle,
    ),
    _Phase.native => Stack(
      children: [
        // A menu over the page hides it, which must not look like loading again.
        if (!_loaded) const Center(child: AppSpinner(size: AppSpinnerSize.md)),
        WebAppNativeView(
          host: ref.read(webAppHostProvider)!,
          hidden: widget.hidden,
          takesKeyboard: widget.full,
          url: _url!,
          onEvent: _onEvent,
          onRefused: () => unawaited(_toBrowser()),
          onPageMessage: _pictures.handle,
        ),
      ],
    ),
    _Phase.browser => _BrowserHandOff(onAgain: () => unawaited(_start())),
    _Phase.failed => Center(
      child: Padding(
        padding: const EdgeInsets.all(AppSpacing.s16),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 480),
          child: AppErrorState(
            message: _failure,
            onRetry: () => unawaited(_start()),
          ),
        ),
      ),
    ),
  };
}

/// Where the page is not shown in the app: it was opened in the browser.
class _BrowserHandOff extends StatelessWidget {
  const _BrowserHandOff({required this.onAgain});

  final VoidCallback onAgain;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            'This app opened in your browser.',
            style: AppText.body.copyWith(color: tokens.textPrimary),
          ),
          const SizedBox(height: AppSpacing.s12),
          AppButton(label: 'Open again', onPressed: onAgain),
        ],
      ),
    );
  }
}
