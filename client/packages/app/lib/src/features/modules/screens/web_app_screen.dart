// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A module's web app on a page of its own (decision 0149): a Flutter header
/// over the page, which is an iframe on the web, a native child view on the
/// desktop runners, and the system browser where neither can load it.
///
/// The page owns the keyboard, Escape included, so nothing here binds a key.
library;

import 'dart:async';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart';

import '../../../external_link.dart';
import '../../../providers/chrome_cover.dart';
import '../../../providers/providers.dart';
import '../../../providers/toasts.dart';
import '../../messages/widgets/image_export.dart';
import '../../../routing/routes.dart';
import '../../settings/providers/linked_accounts.dart'
    show externalUrlLauncherProvider;
import '../providers/web_app_fullscreen.dart';
import '../providers/web_app_host.dart';
import '../providers/web_app_picture.dart';
import '../providers/web_app_url.dart';
import '../providers/web_apps.dart';
import '../widgets/web_app_frame.dart';
import '../widgets/web_app_header.dart';
import '../widgets/web_app_native_view.dart';
import '../widgets/web_app_save_sheet.dart';

enum _Phase { starting, frame, native, browser, failed }

class WebAppScreen extends ConsumerStatefulWidget {
  const WebAppScreen({
    super.key,
    required this.channelId,
    required this.moduleId,
  });

  final String channelId;
  final String moduleId;

  @override
  ConsumerState<WebAppScreen> createState() => _WebAppScreenState();
}

class _WebAppScreenState extends ConsumerState<WebAppScreen> {
  late final ProviderContainer _account;
  late final api.SlimmApi _api;
  late final ExternalUrlLauncher _launcher;
  _Phase _phase = _Phase.starting;
  String? _url;
  String _failure = '';
  bool _fullscreen = false;
  bool _loaded = false;
  int _attempt = 0;
  Timer? _seated;
  StreamSubscription<bool>? _fullscreenChanges;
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
    _api = ref.read(apiProvider);
    _launcher = ref.read(externalUrlLauncherProvider);
    // Escape or the window itself can end full screen without the button.
    _fullscreenChanges = webAppFullscreenChanges().listen((on) {
      if (mounted && on != _fullscreen) setState(() => _fullscreen = on);
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(_start());
    });
  }

  @override
  void dispose() {
    _seated?.cancel();
    _gone.value = true;
    unawaited(_fullscreenChanges?.cancel());
    if (_fullscreen) unawaited(setWebAppFullscreen(false));
    super.dispose();
  }

  void _leave() {
    if (!mounted) return;
    if (context.canPop()) {
      context.pop();
    } else {
      context.go(Routes.channels);
    }
  }

  Future<bool> _confirmPicture(PictureOffer offer) async {
    if (!mounted) return false;
    final apps = _account.read(webAppsProvider(widget.channelId)).valueOrNull;
    final app = apps == null ? null : webAppOf(apps, widget.moduleId);
    // A framed page is above Flutter's drawing and would take the taps meant for the sheet.
    final covers = _account.read(pageCoversProvider.notifier);
    covers.state++;
    try {
      return await showWebAppSaveSheet(
        context,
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
      session = await _api.openWebAppSession(widget.channelId, widget.moduleId);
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
      return app != null && app.playing >= app.maxPlayers;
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
    api.ForbiddenException() => 'You cannot open this app here.',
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

  Future<void> _toggleFullscreen() async {
    final next = !_fullscreen;
    setState(() => _fullscreen = next);
    await setWebAppFullscreen(next);
  }

  @override
  Widget build(BuildContext context) {
    if (!identical(ProviderScope.containerOf(context), _account)) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _leave());
    }
    ref.listen(apiProvider, (previous, next) {
      if (!identical(next, _api)) _leave();
    });
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final apps = ref.watch(webAppsProvider(widget.channelId)).valueOrNull;
    final app = apps == null ? null : webAppOf(apps, widget.moduleId);
    return Scaffold(
      backgroundColor: tokens.surfaceBase,
      body: SafeArea(
        child: Column(
          children: [
            WebAppHeader(
              title: app?.title ?? 'Web app',
              playing: app == null ? null : webAppPlayingWords(app.playing),
              fullscreen: _fullscreen,
              onBack: _leave,
              onFullscreen: _phase == _Phase.native || _phase == _Phase.frame
                  ? () => unawaited(_toggleFullscreen())
                  : null,
            ),
            Expanded(child: _body(tokens)),
          ],
        ),
      ),
    );
  }

  Widget _body(AppTokens tokens) => switch (_phase) {
    _Phase.starting => const Center(child: AppSpinner(size: AppSpinnerSize.md)),
    _Phase.frame => WebAppFrame(
      url: _url!,
      blocked: ref.watch(appChromeCoversPageProvider),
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
