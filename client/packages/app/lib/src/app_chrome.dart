// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The chrome `main.dart` wraps every routed page in.
library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show SystemUiOverlayStyle;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_rtc/rtc.dart' show MirrorSelfViewScope;
import 'api_failure.dart' show loadFailureRetries;
import 'features/accounts/widgets/account_call_pill.dart';
import 'features/composer/widgets/upload_activity_pill.dart';
import 'widgets/enter_activates_buttons.dart';
import 'widgets/hidden_window_rest.dart';
import 'widgets/system_bars.dart';
import 'desktop/desktop_chrome.dart';
import 'desktop/desktop_window_shell.dart';
import 'features/settings/providers/display_density.dart';
import 'features/settings/providers/display_preferences.dart';
import 'features/settings/widgets/theme_trial_host.dart';
import 'providers/phone_landscape.dart';
import 'web_update/web_update_pill.dart';
import 'widgets/app_lock_gate.dart';
import 'widgets/ui_scale_frame.dart';
import 'features/auth/widgets/client_too_old_gate.dart';
import 'features/auth/widgets/server_identity_change_gate.dart';
import 'features/voice/providers/voice_settings_controller.dart';
import 'features/voice/widgets/call_audio_prompt.dart';
import 'features/voice/widgets/spoken_confirm_prompt.dart';
import 'features/voice/widgets/incoming_call_back_guard.dart';
import 'features/voice/widgets/incoming_call_overlay.dart';
import 'features/voice/widgets/picture_in_picture_gate.dart';
import 'features/voice/widgets/popout_host.dart';
import 'features/members/widgets/moderation_error_host.dart';
import 'features/modules/widgets/game_window_layer.dart';
import 'widgets/toast_overlay.dart';
import 'widgets/steady_page_semantics.dart';

/// The one wrapper every top-level `MaterialApp` in this app must apply.
///
/// Pulled out of [SlimMApp.build] so the UI snapshot test harness can import
/// and reuse this exact function rather than rebuilding its own copy: a copy
/// is what previously let the harness render every desktop settings and
/// admin screen at touch density, silently, because it had drifted from what
/// this file actually wraps the router in.
///
/// This is also where [MotionPreferenceController]'s choice reaches
/// [AppMotion.isReduced]: a [Consumer] wrapping the whole routed tree in a
/// [MediaQuery] carrying [overrideMotion]'s answer, rather than a change to
/// [AppMotion] itself, which stays a pure read of whatever `MediaQuery` it is
/// given - the same choke point every animated widget already asks.
///
/// [DesktopChrome] is the outermost layer: the frameless title bar and the
/// first-run tray notice, both no-ops unless [DesktopWindowShell.active] -
/// never true in a plain `flutter test` run, which is what keeps this from
/// changing the tree shape of every other test in this package.
Widget appChromeBuilder(BuildContext context, Widget? child) => Consumer(
  builder: (context, ref, _) {
    final densityWrapped = ListTileTheme.merge(
      dense: !AppTouchTargets.of(context),
      child: ThemeTrialHost(
        child: SteadyPageSemantics(child: child ?? const SizedBox.shrink()),
      ),
    );
    final motionChoice = ref.watch(motionPreferenceControllerProvider);
    final lockedPhone = ref.watch(portraitLockedPhoneProvider);
    final scale = uiScaleFactor(ref.watch(uiScaleControllerProvider));
    final mirrored = MirrorSelfViewScope(
      mirror: ref.watch(
        voiceSettingsControllerProvider.select((s) => s.mirrorSelfView),
      ),
      child: PopOutHost(
        child: HiddenWindowRest(
          child: DesktopChrome(
            child: MediaQuery(
              data: scaleMediaQuery(
                keepPortraitShell(
                  overrideMotion(MediaQuery.of(context), motionChoice),
                  lockedPhone: lockedPhone,
                ),
                scale,
              ),
              // Above the routed tree, its dialogs, toasts and the call overlay: a locked screen covers all of them and takes them out of focus and semantics.
              child: UiScaleFrame(
                scale: scale,
                child: AppLockGate(
                  child: IncomingCallBackGuard(
                    child: Stack(
                      children: [
                        // Outside everything routed: a client the server refuses has nothing useful behind this. Fail-open.
                        ThemeBackdrop(
                          child: ModerationErrorHost(
                            child: ClientTooOldGate(
                              child: ServerIdentityChangeGate(
                                child: PictureInPictureGate(
                                  child: densityWrapped,
                                ),
                              ),
                            ),
                          ),
                        ),
                        // Hidden while the OS floats the call's video: nothing here can be tapped away there.
                        const Positioned.fill(
                          child: HiddenInPictureInPicture(
                            child: Stack(
                              children: [
                                // Above the router, so a running game outlives its route.
                                Positioned.fill(child: GameWindowLayer()),
                                Positioned.fill(child: ToastOverlay()),
                                Positioned.fill(child: WebUpdatePill()),
                                Positioned.fill(child: AccountCallPill()),
                                Positioned.fill(child: UploadActivityPill()),
                                Positioned.fill(child: IncomingCallOverlay()),
                                Positioned.fill(child: CallAudioPrompt()),
                                Positioned.fill(child: SpokenConfirmPrompt()),
                              ],
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: systemBarsFor(Theme.of(context).brightness),
      child: EnterActivatesButtons(
        child: AppLoadRetryPolicy(
          retries: loadFailureRetries,
          child: OnScreenKeyboardWatch(child: mirrored),
        ),
      ),
    );
  },
);
