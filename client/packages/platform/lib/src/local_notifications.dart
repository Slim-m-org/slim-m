// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Shows Android's local, content-free notification for a data-only push,
/// and owns the versioned channels it displays through.
///
/// Android 8+ (API 26) refuses to show anything without a channel, and a
/// channel's importance, sound and vibration are fixed forever once
/// created: the OS silently ignores any later attempt to change them on an
/// existing id. Every channel id here therefore follows `<kind>_v<version>`
/// ("messages_v1", "mentions_v1"; the call channel is Android's own
/// `NotificationCompat.CallStyle` one and lives natively in
/// `IncomingCallNotifier.kt`, which follows the identical convention since
/// `flutter_local_notifications` has no CallStyle support): raising or
/// lowering a channel's settings later means minting that one channel's
/// next version and letting the old id age out, never editing it in place.
/// [LocalAlertChannel] is where a version bump actually happens - each
/// variant's `id` is the one line that changes.
library;

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
// ignore: implementation_imports
import 'package:flutter_local_notifications_linux/src/model/hint.dart';
import 'package:slimm_api/api.dart' show AppLog, LogTag;

import 'browser_attention.dart';
import 'host_platform.dart';
import 'install_format.dart' show runningWindowsToastIcon;
import 'linux_notification_identity_stub.dart'
    if (dart.library.io) 'linux_notification_identity_io.dart'
    as linux_identity;

const _appName = 'slim-m';

const messagesChannelId = 'messages_v1';
const messagesChannelName = 'Messages';
const mentionsChannelId = 'mentions_v1';
const mentionsChannelName = 'Mentions';

/// Deliberately the same id `IncomingCallNotifier.kt` uses. Android's call
/// notification is a native `CallStyle` one and that file owns this channel
/// there, so this side must never create it - see [LocalAlertChannel.calls].
const callsChannelId = 'calls_v1';
const callsChannelName = 'Calls';
const securityChannelId = 'security_v1';
const securityChannelName = 'Security alerts';
const voiceChannelId = 'voice_v1';
const voiceChannelName = 'Voice activity';

/// What Windows files a toast under; the plugin registers it for the user.
/// The runner gives the process and its shortcuts the same id (shortcut_identity.h).
const windowsAppUserModelId = 'top.npcserver.slimm';

/// The runner channel that removes a toast this app posted.
const windowsToastsChannelName = 'slimm/windows_toasts';
const _windowsActivationGuid = '6f1d2b5e-3c0a-4e7b-9a52-5d8e1c4b7a31';

/// The desktop entry the Linux launcher installs; notification servers key per-app settings and the icon on it.
const linuxDesktopEntry = 'top.npcserver.slimm';

/// The Android channel a plain content-free alert posts through, and the
/// stable notification id it replaces rather than stacks beside.
///
/// Two channels rather than one, even with both at the same importance
/// today: a channel is the only unit Android's own notification settings
/// let a person control per *kind* of alert, so someone who wants a mention
/// to buzz but an ordinary message to stay quiet - or the reverse - needs
/// them split apart from the start. Collapsing the two into one channel now
/// and splitting later would need the exact same mint-a-new-id dance the
/// library doc above describes, for a distinction a person can already
/// reach for the day this ships.
enum LocalAlertChannel {
  messages(
    id: messagesChannelId,
    name: messagesChannelName,
    description: 'New messages.',
    notificationId: 1,
    chat: true,
  ),
  mentions(
    id: mentionsChannelId,
    name: mentionsChannelName,
    description: 'Messages that mention you.',
    notificationId: 2,
    chat: true,
  ),

  /// An incoming call, which is the one kind that has to interrupt.
  ///
  /// [critical] is what makes that possible on Linux. A ring cannot be
  /// delivered by raising the window: Wayland forbids focus stealing, so the
  /// app's own `show`/`focus` call reaches nobody who is looking at another
  /// application - which is exactly when a ring matters. Critical urgency is
  /// the mechanism the desktop does honour: KDE shows those over a fullscreen
  /// window and does not time them out.
  calls(
    id: callsChannelId,
    name: callsChannelName,
    description: 'Someone is calling you.',
    notificationId: 3,
    critical: true,
  ),

  /// Account security alerts, such as a sign-in from a new device. Its own
  /// channel so a person can keep these loud while muting ordinary chat.
  security(
    id: securityChannelId,
    name: securityChannelName,
    description: 'Sign-ins and other account security alerts.',
    notificationId: 4,
  ),

  /// A call starting, growing or going live in a voice channel the member asked to hear about.
  voice(
    id: voiceChannelId,
    name: voiceChannelName,
    description: 'Calls starting or going live in channels you follow.',
    notificationId: 5,
  );

  const LocalAlertChannel({
    required this.id,
    required this.name,
    required this.description,
    required this.notificationId,
    this.critical = false,
    this.chat = false,
  });

  final String id;
  final String name;
  final String description;

  /// Whether this kind may interrupt: urgency critical on Linux. Only
  /// [calls] sets it - a channel that interrupts for something the reader
  /// could have caught later is the thing that makes people turn
  /// notifications off.
  final bool critical;

  /// Whether this is a chat message, which notification servers style as one.
  final bool chat;

  /// Whether Android creates this channel itself, in which case this side
  /// must not. [calls] is Android's native `CallStyle` channel
  /// (`IncomingCallNotifier.kt`, same id): a channel's importance and sound
  /// are fixed forever by whoever creates it first, so creating it here would
  /// race the native one and could leave a call notification stuck with
  /// settings meant for a desktop alert.
  bool get androidOwnsThis => this == LocalAlertChannel.calls;

  /// A fixed id per channel rather than one shared id: a person can
  /// legitimately have an unread ordinary message and an unread mention at
  /// once, and collapsing both onto one notification id would silently
  /// drop whichever arrived first the moment the second one replaced it.
  final int notificationId;
}

/// Registers the plugin's Android platform implementation, the way the real
/// plugin does for itself in a running app. A plain `flutter_test` run never
/// does this on its own, so a test that constructs [LocalNotifications] with
/// `isAndroid: true` and lets it reach the real plugin (rather than
/// injecting a fake [AndroidPermissionRequester]) needs to call this first,
/// typically from `setUpAll` - without it, resolving the Android
/// implementation throws `LateInitializationError` instead of behaving like
/// any other unregistered platform.
@visibleForTesting
void registerAndroidLocalNotificationsPluginForTest() {
  AndroidFlutterLocalNotificationsPlugin.registerWith();
}

/// The minimal Android runtime-permission surface [LocalNotifications]
/// needs, factored out so a test can report "denied" (or "granted") without
/// a real Android device or plugin channel behind it - the same
/// seam-behind-an-interface shape [FcmTokenSource] uses in this package.
abstract interface class AndroidPermissionRequester {
  /// Requests Android's POST_NOTIFICATIONS permission (a no-op grant below
  /// API 33) and reports whether the app is left permitted to show
  /// notifications, one way or another.
  Future<bool> requestNotificationsPermission();

  /// Whether the app may show notifications right now, without asking.
  Future<bool> areNotificationsEnabled();
}

/// The real seam, backed by the plugin's own Android implementation.
class _PluginPermissionRequester implements AndroidPermissionRequester {
  _PluginPermissionRequester(this._plugin);
  final FlutterLocalNotificationsPlugin _plugin;

  @override
  Future<bool> requestNotificationsPermission() async {
    final android = _plugin.resolvePlatformSpecificImplementation<
        AndroidFlutterLocalNotificationsPlugin>();
    return await android?.requestNotificationsPermission() ?? false;
  }

  @override
  Future<bool> areNotificationsEnabled() async {
    final android = _plugin.resolvePlatformSpecificImplementation<
        AndroidFlutterLocalNotificationsPlugin>();
    return await android?.areNotificationsEnabled() ?? false;
  }
}

/// Displays the fixed local notification a data-only push needs on Android,
/// and creates the versioned channel it displays through.
///
/// Android, Linux and Windows. iOS shows its alert straight from APNs with no
/// app code involved (a `kind` that should alert already carries a plain-text
/// `aps.alert` the OS renders itself), and the web has no notification plugin
/// behind this to call. Linux has no remote push, so nothing wakes a closed
/// app - but a running desktop app posts through org.freedesktop.Notifications
/// (the flutter_local_notifications_linux D-Bus backend, pure Dart, no native
/// registration) when a message arrives unfocused; see `push_controller.dart`.
/// Windows posts a toast through the plugin's own native library, which
/// registers the [windowsAppUserModelId] for the current user on first use, so
/// the installer needs no shortcut work for it. macOS is not wired yet.
class LocalNotifications {
  LocalNotifications({
    FlutterLocalNotificationsPlugin? plugin,
    bool? isAndroid,
    bool? isLinux,
    bool? isWindows,
    AndroidPermissionRequester? permissionRequester,
    Future<void> Function(String? payload)? onActivated,
    MethodChannel? windowsToasts,
    BrowserAttention? browser,
    String? windowsIconPath,
  })  : _windowsIconPath = windowsIconPath,
        _onActivated = onActivated,
        _browser = browser,
        _windowsToasts =
            windowsToasts ?? const MethodChannel(windowsToastsChannelName),
        _plugin = plugin ?? FlutterLocalNotificationsPlugin(),
        _isAndroid = isAndroid ?? isAndroidHost,
        _isLinux = isLinux ?? isLinuxHost,
        _isWindows = isWindows ?? isWindowsHost,
        _permissionRequester = permissionRequester;

  /// Names Linux notifications after the app, not the bundle's pubspec name;
  /// call once at startup, after Flutter has registered its plugins.
  static void nameLinuxNotifications() {
    if (isLinuxHost) linux_identity.registerLinuxNotificationIdentity(_appName);
  }

  final FlutterLocalNotificationsPlugin _plugin;
  final MethodChannel _windowsToasts;
  final bool _isAndroid;
  final bool _isLinux;
  final bool _isWindows;
  BrowserAttention? _browser;
  final String? _windowsIconPath;
  final _postedOnDesktop = <int>{};

  /// Called when the person clicks a notification, with the payload it was shown with.
  final Future<void> Function(String? payload)? _onActivated;

  /// The platforms this actually displays on today. iOS/web render (or do
  /// not) without this class; macOS is not wired yet.
  bool get _supported => _isAndroid || _isLinux || _isWindows;

  /// Nullable rather than defaulted in the initializer list: the default wraps
  /// `_plugin`, and an initializer list cannot read a field it is still in the
  /// middle of assigning. Built lazily in requestPermission instead.
  final AndroidPermissionRequester? _permissionRequester;
  Future<void>? _ready;

  /// The launching tap belongs to the process, not to any one account container.
  static bool _launchPayloadTaken = false;

  @visibleForTesting
  static void resetLaunchPayloadTakenForTest() => _launchPayloadTaken = false;

  /// Creates every [LocalAlertChannel] and initializes the plugin. Every
  /// call here is idempotent on the native side, so calling this more than
  /// once - including once per background isolate, which cannot remember it
  /// already ran - is safe: an unchanged channel id is a no-op, and Android
  /// only reads a changed name or description back out of it, never
  /// importance.
  ///
  /// Deliberately does NOT request notification permission: that needs an
  /// Activity, and this is called from [show], which FCM invokes from its
  /// own Activity-less background isolate for every backgrounded or killed
  /// push - the one path that exists to display those at all. Asking here
  /// used to throw in exactly that isolate, silently dropping every
  /// backgrounded notification. See [requestPermission] for where the ask
  /// actually belongs.
  Future<void> _ensureReady() async {
    if (!_supported) return;
    final ready = _ready ??= _initialize();
    try {
      await ready;
    } catch (_) {
      if (identical(_ready, ready)) _ready = null;
      rethrow;
    }
  }

  Future<void> _initialize() async {
    // Windows' init pumps the message loop and can draw a frame, so it must not run on a caller's build stack.
    if (_isWindows) await Future<void>.delayed(Duration.zero);
    if (_isAndroid) {
      final android = _plugin.resolvePlatformSpecificImplementation<
          AndroidFlutterLocalNotificationsPlugin>();
      // Channels are an Android concept; Linux has no per-kind channel here.
      for (final channel in LocalAlertChannel.values) {
        if (channel.androidOwnsThis) continue;
        await android?.createNotificationChannel(
          AndroidNotificationChannel(
            channel.id,
            channel.name,
            description: channel.description,
            importance: Importance.high,
          ),
        );
      }
    }
    await _plugin.initialize(
      InitializationSettings(
        android:
            const AndroidInitializationSettings('@drawable/ic_stat_notify'),
        linux: LinuxInitializationSettings(
          defaultActionName: 'Open slim-m',
          defaultIcon: ThemeLinuxIcon(linuxDesktopEntry),
        ),
        windows: WindowsInitializationSettings(
          appName: _appName,
          iconPath:
              _isWindows ? _windowsIconPath ?? runningWindowsToastIcon() : null,
          appUserModelId: windowsAppUserModelId,
          guid: _windowsActivationGuid,
        ),
      ),
      onDidReceiveNotificationResponse: (response) => unawaited(
        _onActivated?.call(response.payload) ?? Future<void>.value(),
      ),
    );
  }

  /// Requests Android's runtime notification permission (Android 13+; a
  /// no-op grant on everything older), and reports whether notifications
  /// are actually permitted afterwards.
  ///
  /// Callers MUST only ever invoke this from the foreground app - somewhere
  /// with a live Activity, such as in response to a fresh sign-in or an app
  /// resume - never from FCM's background isolate: asking the OS to show a
  /// permission dialog needs an Activity to show it in front of, and this
  /// throws there instead of prompting anyone. [show] never calls this for
  /// exactly that reason.
  Future<bool> requestPermission() async {
    if (!_isAndroid) return true;
    await _ensureReady();
    final requester =
        _permissionRequester ?? _PluginPermissionRequester(_plugin);
    return requester.requestNotificationsPermission();
  }

  /// Whether Android currently lets this app show notifications, read without
  /// prompting; null off Android or when the plugin cannot say.
  Future<bool?> notificationsEnabled() async {
    if (!_isAndroid) return null;
    try {
      await _ensureReady();
      final requester =
          _permissionRequester ?? _PluginPermissionRequester(_plugin);
      return await requester.areNotificationsEnabled();
    } catch (error, stack) {
      AppLog.swallowed(LogTag.platform,
          'Could not read the notification permission', error, stack);
      return null;
    }
  }

  /// Shows [text] on [channel], replacing whatever this app last showed under
  /// the same id, so a burst reads as its latest line. [id] defaults to the
  /// channel's own; a message preview passes one per conversation. [title]
  /// defaults to the app's name. [quiet] updates one already posted without
  /// popping or sounding again.
  Future<void> show(
    String text, {
    required LocalAlertChannel channel,
    String? title,
    String? payload,
    int? id,
    bool quiet = false,
  }) async {
    if (kIsWeb) {
      return _showInBrowser(
        text,
        title: title,
        payload: payload,
        id: id ?? channel.notificationId,
      );
    }
    if (!_supported) return;
    await _ensureReady();
    if (_isLinux || _isWindows) {
      final shownId = id ?? channel.notificationId;
      final repeat = !_postedOnDesktop.add(shownId);
      if (_isLinux && repeat && !quiet) await _closeBeforeRepost(shownId);
    }
    await _plugin.show(
      id ?? channel.notificationId,
      title ?? _appName,
      text,
      NotificationDetails(
        android: AndroidNotificationDetails(
          channel.id,
          channel.name,
          importance: Importance.high,
          priority: Priority.high,
          onlyAlertOnce: quiet,
        ),
        // Linux takes no channel; a repeated id is closed and reposted so it pops again and still leaves one banner per id.
        linux: LinuxNotificationDetails(
          suppressSound: quiet,
          urgency: channel.critical
              ? LinuxNotificationUrgency.critical
              : LinuxNotificationUrgency.normal,
          category: channel.chat ? LinuxNotificationCategory.imReceived : null,
          customHints: [
            LinuxNotificationCustomHint(
              'desktop-entry',
              LinuxHintStringValue(linuxDesktopEntry),
            ),
          ],
        ),
        windows: WindowsNotificationDetails(
          scenario:
              channel.critical ? WindowsNotificationScenario.urgent : null,
          audio: quiet ? WindowsNotificationAudio.silent() : null,
        ),
      ),
      payload: payload,
    );
  }

  /// Linux servers update a replaced banner in place without popping it, so the previous one is closed and the repost opens a fresh bubble.
  Future<void> _closeBeforeRepost(int id) async {
    try {
      await _plugin.cancel(id);
    } on Object catch (error, stack) {
      AppLog.swallowed(
          LogTag.platform, 'Could not close the previous banner', error, stack);
    }
  }

  Future<void> _showInBrowser(
    String text, {
    required String? title,
    required String? payload,
    required int id,
  }) async {
    (_browser ??= BrowserAttention()).notify(
      title ?? _appName,
      text,
      tag: '$id',
      onClick: () =>
          unawaited(_onActivated?.call(payload) ?? Future<void>.value()),
    );
  }

  /// Takes down whatever this app is currently showing on [channel].
  ///
  /// [LocalAlertChannel.calls] is why this exists: a critical notification
  /// does not time out, so a ring that was answered, declined, or swept would
  /// otherwise sit on screen claiming someone is still calling.
  Future<void> cancel(LocalAlertChannel channel) async {
    if (!_supported) return;
    await _ensureReady();
    await _plugin.cancel(channel.notificationId);
    if (_isWindows) await _removeWindowsToast(channel.notificationId);
  }

  /// The plugin's cancel needs package identity, which an installed or
  /// unzipped build lacks, so the runner removes the toast by its AUMID.
  Future<void> _removeWindowsToast(int id) async {
    try {
      await _windowsToasts.invokeMethod<bool>('remove', {
        'tag': '$id',
        'aumid': windowsAppUserModelId,
      });
    } on PlatformException catch (error, stack) {
      AppLog.swallowed(
          LogTag.push, 'Could not take a toast down', error, stack);
    } on MissingPluginException catch (error, stack) {
      AppLog.swallowed(
          LogTag.push, 'Could not take a toast down', error, stack);
    }
  }

  /// The payload of the notification whose tap launched this process, or null when it was not launched by one.
  ///
  /// Android and Windows, where a tap can start the process. It also initializes the plugin in the main isolate, which is what makes later taps reach `onActivated`.
  Future<String?> launchPayload() async {
    if (!_isAndroid && !_isWindows) return null;
    await _ensureReady();
    if (_launchPayloadTaken) return null;
    _launchPayloadTaken = true;
    final details = await _plugin.getNotificationAppLaunchDetails();
    if (details == null || !details.didNotificationLaunchApp) return null;
    return details.notificationResponse?.payload;
  }

  /// Desktop has no list of what is showing, so only ids this process posted are taken down.
  Future<void> _cancelShownOnDesktop(Set<int> staleIds) async {
    final stale = _postedOnDesktop.intersection(staleIds);
    if (stale.isEmpty) return;
    _postedOnDesktop.removeAll(stale);
    await _ensureReady();
    for (final id in stale) {
      if (_isLinux) await _plugin.cancel(id);
      if (_isWindows) await _removeWindowsToast(id);
    }
  }

  /// Takes down the notifications this app is showing whose id is in [staleIds], leaving every other one up.
  Future<void> cancelShown(Set<int> staleIds) async {
    if (staleIds.isEmpty) return;
    if (_isLinux || _isWindows) return _cancelShownOnDesktop(staleIds);
    if (!_isAndroid) return;
    await _ensureReady();
    final shown = await _plugin.getActiveNotifications();
    for (final notification in shown) {
      final id = notification.id;
      if (id != null && staleIds.contains(id)) await _plugin.cancel(id);
    }
  }
}
