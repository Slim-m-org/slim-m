// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Platform-facing seams, kept behind interfaces so the app never depends on a
/// specific platform mechanism.
library;

export 'src/apns_token_channel.dart';
export 'src/app_badge_channel.dart';
export 'src/callkit_incoming_channel.dart';
export 'src/app_lock_window_channel.dart';
export 'src/bluetooth_permission_channel.dart';
export 'src/notification_settings_channel.dart';
export 'src/upload_keep_alive.dart';
export 'src/orientation_channel.dart';
export 'src/biometric_auth_channel.dart';
export 'src/call_lifecycle_channel.dart';
export 'src/call_presentation.dart';
export 'src/call_notifications.dart';
export 'src/call_service.dart';
export 'src/clipboard_image_png.dart' show isPng, toPng;
export 'src/clipboard_file_writer.dart';
export 'src/clipboard_staging.dart'
    show clipboardStagingRoot, stageClipboardFile;
export 'src/safe_file_name.dart' show safeFileName;
export 'src/clipboard_image_writer.dart';
export 'src/browser_attention.dart';
export 'src/cross_tab.dart';
export 'src/tab_channel.dart';
export 'src/device_name.dart';
export 'src/device_push_keys.dart';
export 'src/fcm_token_channel.dart';
export 'src/test_lab_channel.dart';
export 'src/host_platform.dart';
export 'src/push_envelope.dart';
export 'src/autostart.dart';
export 'src/install_format.dart';
export 'src/key_store.dart';
export 'src/linux_desktop_bus_stub.dart'
    if (dart.library.io) 'src/linux_desktop_bus_io.dart';
export 'src/local_notifications.dart';
export 'src/windows_toast_icon.dart';
export 'src/notification_tap_channel.dart';
export 'src/now_playing.dart';
export 'src/global_hotkeys.dart';
export 'src/global_hotkeys_keys.dart'
    show portalTriggerFor, windowsVirtualKeyFor;
export 'src/migrating_key_store.dart';
export 'src/persistent_key_store.dart';
export 'src/polled_stream.dart';
export 'src/shared_stream.dart';
export 'src/picture_in_picture_channel.dart';
export 'src/screen_overlay.dart';
export 'src/screen_overlay_channel.dart';
export 'src/session_lock_channel.dart';
export 'src/shortcuts.dart';
export 'src/system_idle.dart';
export 'src/system_name.dart';
export 'src/tab_flag.dart';
export 'src/browser_name.dart' show describeBrowser;
export 'src/taskbar_attention.dart';
export 'src/kwin_keep_above_stub.dart'
    if (dart.library.io) 'src/kwin_keep_above.dart';
