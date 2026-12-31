// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
package top.npcserver.slimm

import android.content.Intent
import android.content.res.Configuration
import android.os.Bundle
import android.view.WindowManager
import androidx.activity.OnBackPressedCallback
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

/**
 * `FlutterFragmentActivity`, not the template's `FlutterActivity`: the
 * biometric app lock's `local_auth_android` implementation shows Android's
 * `BiometricPrompt`, which needs a `FragmentActivity` to attach a
 * `DialogFragment` to and throws at call time against a plain `Activity`.
 */
class MainActivity : FlutterFragmentActivity() {
    private val pictureInPicture = PictureInPictureBridge(this)
    private var videoFullscreen = false
    private val fileExport = FileExportChannel(this)
    private val bluetoothPermission = BluetoothPermissionChannel(this)
    private val shareIntake by lazy { ShareIntakeChannel(applicationContext) }

    /**
     * Locks phones to portrait and leaves tablets alone.
     *
     * The decision comes from `R.bool.slimm_portrait_only`, which the
     * values-sw600dp override flips to false, because sw600dp is Android's
     * own phone/tablet line and it is resolved against the live device
     * configuration here. It could not be `android:screenOrientation` in the
     * manifest: that attribute is read while parsing the package with the
     * default configuration, so the qualified resource would never be picked
     * and every tablet would be locked as well.
     *
     * The back callback is registered before `super.onCreate` creates the
     * Flutter fragment, so the fragment's own callback outranks it and route
     * pops still reach Dart. Only a Back that Flutter declines (the root
     * route) falls through to it, and it sends the task to the background
     * instead of finishing: finishing destroys the engine, which silently
     * ended a voice call while WebRTC and the call notification lived on.
     */
    override fun onCreate(savedInstanceState: Bundle?) {
        onBackPressedDispatcher.addCallback(this, object : OnBackPressedCallback(true) {
            override fun handleOnBackPressed() {
                moveTaskToBack(true)
            }
        })
        super.onCreate(savedInstanceState)
        applyOrientationLock()
        // A recreated activity keeps its launch intent; only the first creation is a new share.
        if (savedInstanceState == null) shareIntake.onIntent(intent, warm = false)
    }

    /** A share sent while slim-m is already running arrives here instead of onCreate. */
    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        shareIntake.onIntent(intent, warm = true)
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        ClipboardImageChannel(applicationContext).attach(flutterEngine.dartExecutor.binaryMessenger)
        fileExport.attach(flutterEngine.dartExecutor.binaryMessenger)
        shareIntake.attach(flutterEngine.dartExecutor.binaryMessenger)
        pictureInPicture.attach(flutterEngine.dartExecutor.binaryMessenger)
        bluetoothPermission.attach(flutterEngine.dartExecutor.binaryMessenger)
        AudioFactsChannel(applicationContext).attach(flutterEngine.dartExecutor.binaryMessenger)
        UploadKeepAliveChannel(applicationContext).attach(flutterEngine.dartExecutor.binaryMessenger)
        NotificationSettingsChannel(this).attach(flutterEngine.dartExecutor.binaryMessenger)
        // The Play build has no install permission and Play updates it, so it leaves the sideload updater out.
        if (BuildConfig.SIDELOAD_UPDATER) {
            ApkInstallChannel(this).attach(flutterEngine.dartExecutor.binaryMessenger)
        }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, APP_LOCK_WINDOW_CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "setPrivacyShield" -> {
                        setPrivacyShield(call.arguments as? Boolean ?: false)
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, ORIENTATION_CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "allowLandscape" -> result.success(allowLandscape(call.arguments as? Boolean ?: false))
                    else -> result.notImplemented()
                }
            }
    }

    /**
     * Lets a portrait-locked phone rotate while a call's video is full screen
     * (decision 0058), and locks it again after. A tablet is never locked, so
     * it reports false and nothing changes; see `OrientationChannel` in
     * `packages/platform`.
     */
    private fun allowLandscape(allowed: Boolean): Boolean {
        if (!resources.getBoolean(R.bool.slimm_portrait_only)) return false
        videoFullscreen = allowed
        applyOrientationLock()
        return true
    }

    private fun applyOrientationLock() {
        requestedOrientation = WindowRules.orientation(
            portraitOnly = resources.getBoolean(R.bool.slimm_portrait_only),
            videoFullscreen = videoFullscreen,
        )
    }

    /** A fold, unfold or window resize changes the width class without recreating the activity. */
    override fun onConfigurationChanged(newConfig: Configuration) {
        super.onConfigurationChanged(newConfig)
        applyOrientationLock()
    }

    override fun onRequestPermissionsResult(requestCode: Int, permissions: Array<out String>, grantResults: IntArray) {
        if (!bluetoothPermission.onResult(requestCode, grantResults)) {
            super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        }
    }

    override fun onResume() {
        super.onResume()
        pictureInPicture.onResumed()
    }

    override fun startActivity(intent: Intent, options: Bundle?) {
        pictureInPicture.onOwnLaunch()
        super.startActivity(intent, options)
    }

    @Deprecated("Plugins launch pickers through this overload.")
    override fun startActivityForResult(intent: Intent, requestCode: Int, options: Bundle?) {
        pictureInPicture.onOwnLaunch()
        @Suppress("DEPRECATION")
        super.startActivityForResult(intent, requestCode, options)
    }

    override fun onUserLeaveHint() {
        super.onUserLeaveHint()
        pictureInPicture.onUserLeaveHint()
    }

    override fun onPictureInPictureModeChanged(isInPictureInPictureMode: Boolean, newConfig: Configuration) {
        super.onPictureInPictureModeChanged(isInPictureInPictureMode, newConfig)
        pictureInPicture.onModeChanged(isInPictureInPictureMode)
    }

    /**
     * The Android half of the app lock's privacy shield (see
     * `AppLockWindowChannel` in `packages/platform`, and `SceneDelegate.swift`
     * for the iOS half). `FLAG_SECURE` blocks a screenshot or a screen
     * recording of slim-m's content and blanks its thumbnail in the
     * recent-apps switcher, in one call. Off by default; Dart sets this once
     * the app-lock preference restores, and again on every toggle.
     */
    private fun setPrivacyShield(enabled: Boolean) {
        if (enabled) {
            window.addFlags(WindowManager.LayoutParams.FLAG_SECURE)
        } else {
            window.clearFlags(WindowManager.LayoutParams.FLAG_SECURE)
        }
    }

    companion object {
        private const val APP_LOCK_WINDOW_CHANNEL = "top.npcserver.slimm/app_lock_window"
        private const val ORIENTATION_CHANNEL = "top.npcserver.slimm/orientation"
    }
}
