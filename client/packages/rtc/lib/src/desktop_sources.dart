// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Enumerating what a desktop will let this app capture.
///
/// On desktop this is not optional and not a nicety. `getDisplayMedia` matches
/// the requested id against a list the native plugin only fills in when
/// `getSources` is called, so asking to share without enumerating first fails
/// with `source not found!` no matter what else is right. That was the whole
/// Fedora screen-share bug.
///
/// A second, narrower Linux/desktop gap lives one layer below this file, in
/// flutter_webrtc 1.6.0's own `common/cpp` plugin, and is not closeable from
/// here. `MediaStreamTrackDispose`/`MediaStreamDispose`
/// (`flutter_media_stream.cc`) only call `StopCapture()` on a capturer found
/// in `video_capturers_`, and `GetDisplayMedia` (`flutter_screen_capture.cc`)
/// never registers its `desktop_capturer` into that map - only the camera
/// path (`getUserMedia`) does, so a screen-share track gets no *explicit,
/// immediate* stop call on disposal the way a camera track does.
///
/// That is not the same as "nothing ever stops it": `webrtc-sdk/libwebrtc`'s
/// own `ScreenCapturerTrackSource::~ScreenCapturerTrackSource()` calls
/// `capturer->Stop()`, and its destructor tears down the underlying platform
/// capturer, once every reference the flutter_webrtc plugin itself holds is
/// dropped - which `VoiceSession` already causes on every call-ending path
/// (unpublish, `trackDispose`, `streamDispose`, all reached from
/// `_teardown`/`_onDisconnected`). Whether that reference-counted path is
/// what is actually failing in practice, versus the platform's own recording
/// indicator lagging the capture stopping, is not something this package can
/// tell apart without a real Linux desktop capture session. A small patch to
/// register the desktop capturer the same way the camera path does, closing
/// the gap explicitly rather than leaning on refcounting alone, is proposed
/// upstream rather than carried as a fork - see
/// docs/research/linux-screen-share-teardown-2026-08-11/ for the reasoning
/// and the patch itself.
library;

import 'package:flutter/services.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart' as webrtc;
import 'package:livekit_client/livekit_client.dart' as lk;

import 'screen_share.dart';
import 'share_portal.dart';
import 'share_source_pictures.dart';
import 'package:slimm_api/api.dart' show AppLog, LogTag;

/// The title of the app's own screen overlay and call panel windows, as the Windows runner names them.
const ownOverlayWindowTitle = 'slim-m screen overlay';

/// The title of the app's main window, as the Windows runner names it.
const ownMainWindowTitle = 'slim-m';

/// The seam. The default implementation talks to libwebrtc's desktop
/// capturer; a test supplies its own.
abstract class DesktopSources {
  /// Whether a share on this platform must name a source. False on mobile,
  /// where the OS owns the choice and there is nothing to enumerate.
  bool get required;

  /// Whether presenting several enumerated sources for a person to choose
  /// between is a real choice, worth its own picker.
  ///
  /// False on Linux under Wayland. `list` still has to run there (see the
  /// class doc), but the real choice, of a screen or a window, happens in
  /// xdg-desktop-portal's own picker, which negotiates the capture
  /// independently of whatever id this app hands it - asking here too is a
  /// second dialog for one choice. X11, macOS and Windows have no such native
  /// picker, so this app's sheet is their only one.
  bool get sourcePickerUseful;

  Future<List<ScreenShareSource>> list();

  /// The id of a running capture its platform gave up on, such as a shared
  /// window that was closed. Empty when the platform names no source.
  Stream<String> get captureErrors;

  /// The source id of a shared screen that has no picture for now; reported by the screen capturer.
  Stream<String> get capturePaused;

  /// The source id of a paused screen whose picture is back.
  Stream<String> get captureResumed;
}

/// The plugin's own method channel; `resetDesktopSources` exists only in a
/// flutter_webrtc carrying docs/research/linux-wayland-share-switch-2026-09-29.
const _webrtcChannel = MethodChannel('FlutterWebRTC.Method');

class WebrtcDesktopSources implements DesktopSources {
  /// [isLinux], [isWindows] and [viaPortal] exist so a test can drive those branches.
  const WebrtcDesktopSources({bool? isLinux, bool? isWindows, bool? viaPortal})
      : _isLinux = isLinux,
        _isWindows = isWindows,
        _viaPortal = viaPortal;

  final bool? _isLinux;
  final bool? _isWindows;
  final bool? _viaPortal;

  bool get _linux => _isLinux ?? lk.lkPlatformIs(lk.PlatformType.linux);

  bool get _windows => _isWindows ?? lk.lkPlatformIs(lk.PlatformType.windows);

  bool get _portal => _linux && (_viaPortal ?? sharesThroughPortal());

  @override
  bool get required => lk.lkPlatformIsDesktop();

  @override
  bool get sourcePickerUseful => !_portal;

  @override
  Stream<String> get captureErrors => required
      ? webrtc.desktopCapturer.onCaptureError.stream
      : const Stream.empty();

  @override
  Stream<String> get capturePaused => required
      ? webrtc.desktopCapturer.onCapturePaused.stream
      : const Stream.empty();

  @override
  Stream<String> get captureResumed => required
      ? webrtc.desktopCapturer.onCaptureResumed.stream
      : const Stream.empty();

  /// flutter_webrtc caches the portal session for the life of the process, so
  /// a share started after the first one would silently reuse its screen.
  /// Best effort: an unpatched plugin has no such method and keeps the cache.
  Future<void> _dropPortalSession() async {
    try {
      await _webrtcChannel.invokeMethod<void>(
        'resetDesktopSources',
      );
    } on MissingPluginException catch (error, stack) {
      AppLog.swallowed(LogTag.voice,
          'Could not reset the screen share source list', error, stack);
      return;
    }
  }

  /// Windows are listed too except under Wayland, where the portal lists them and asking the plugin crashed, and on Windows the applications that have one; screens first, then applications, then windows ([ScreenShareSource]); untitled windows and the app's own overlay left out.
  /// On Wayland the plugin must hold back libwebrtc's portal session for this list, or the first share shows the chooser twice (`scripts/linux-portal-probe/run.sh`).
  @override
  Future<List<ScreenShareSource>> list() async {
    if (!required) return const [];
    if (_portal) await _dropPortalSession();
    if (_linux && !_portal) collectShareSourcePictures();
    final types = [
      webrtc.SourceType.Screen,
      if (!_portal) webrtc.SourceType.Window,
      if (_windows) webrtc.SourceType.Application,
    ];
    final sources = await webrtc.desktopCapturer.getSources(types: types);
    final screens = <ScreenShareSource>[];
    final applications = <ScreenShareSource>[];
    final windows = <ScreenShareSource>[];
    for (final source in sources) {
      if (source.type == webrtc.SourceType.Application) {
        applications.add(
          ScreenShareSource(
            id: source.id,
            name: source.name,
            isApplication: true,
          ),
        );
      } else if (source.type == webrtc.SourceType.Window) {
        final title = source.name.trim();
        if (title.isEmpty || title == ownOverlayWindowTitle) continue;
        windows.add(
          ScreenShareSource(
            id: source.id,
            name: source.name,
            isWindow: true,
            isOwnWindow: _windows && title == ownMainWindowTitle,
          ),
        );
      } else {
        screens.add(ScreenShareSource(id: source.id, name: source.name));
      }
    }
    return [...screens, ...applications, ...windows];
  }
}
