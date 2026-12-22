package com.mystyle.purelive

import android.app.AlertDialog
import android.app.UiModeManager
import android.content.Context
import android.content.pm.PackageManager
import android.content.res.Configuration
import android.hardware.display.DisplayManager
import android.media.AudioManager
import android.os.BatteryManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.Process
import android.os.SystemClock
import android.provider.Settings
import android.text.InputFilter
import android.text.InputType
import android.util.TypedValue
import android.view.Display
import android.view.KeyEvent
import android.view.Surface
import android.view.SurfaceView
import android.view.View
import android.view.ViewGroup
import android.view.WindowManager
import android.view.inputmethod.EditorInfo
import android.view.inputmethod.InputMethodManager
import android.widget.EditText
import android.widget.FrameLayout
import android.window.BackEvent
import android.window.OnBackAnimationCallback
import android.window.OnBackInvokedCallback
import android.window.OnBackInvokedDispatcher
import com.alexmercerind.media_kit_video.NativeSurfaceViewHost
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.android.TransparencyMode
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.atomic.AtomicBoolean

/**
 * Android TV main activity.
 *
 * Keeps the transparent FlutterSurfaceView underlay mode required by
 * `NativeSurfaceViewHost` hardware video playback, plus:
 * - `pure_live/display_mode`: display refresh rate control & video frame rate matching;
 * - `pure_live/predictive_back`: live room back-key arbitration;
 * - `pure_live/app`: `moveToBack`, `isTelevision`, `setSplashTheme`, `startupInfo`,
 *   `reportFullyDrawn`, and native `inputText` dialog for TV remote/keyboard;
 * - `pure_live/device_controls`: media volume, window brightness, battery level;
 * - `AppChannelsPlugin` (`pure_live/secret_cipher`) and `SystemAccessPlugin`.
 */
class MainActivity : FlutterActivity() {
    private var remoteInputId: Long? = null
    private var remoteInputEditor: EditText? = null
    private var remoteInputDialog: AlertDialog? = null

    companion object {
        private const val DISPLAY_MODE_CHANNEL = "pure_live/display_mode"
        private const val PREDICTIVE_BACK_CHANNEL = "pure_live/predictive_back"
        private const val APP_CHANNEL = "pure_live/app"
        private const val DEVICE_CONTROLS_CHANNEL = "pure_live/device_controls"
        private val coldStartTaken = AtomicBoolean(false)
    }

    private var highRefreshRateEnabled = false
    private var playbackFrameRate = 0f
    private var playbackWindowRate = 0f
    private var displayModeChannel: MethodChannel? = null
    private var predictiveBackChannel: MethodChannel? = null
    private var predictiveBackEnabled = false
    private var predictiveBackRegistered = false
    private var displayListenerRegistered = false
    private var lastPublishedDisplayModeInfo: Map<String, Any>? = null
    private val mainHandler = Handler(Looper.getMainLooper())
    private val displayModeRefresh = Runnable {
        val info = applyRefreshRate()
        if (info != lastPublishedDisplayModeInfo) {
            lastPublishedDisplayModeInfo = info
            displayModeChannel?.invokeMethod("displayModeChanged", info)
        }
    }
    private val displayListener = object : DisplayManager.DisplayListener {
        override fun onDisplayAdded(displayId: Int) = scheduleDisplayModeRefresh()
        override fun onDisplayRemoved(displayId: Int) = scheduleDisplayModeRefresh()
        override fun onDisplayChanged(displayId: Int) {
            val currentDisplayId = activeDisplay()?.displayId
            if (currentDisplayId == null || currentDisplayId == displayId) {
                scheduleDisplayModeRefresh()
            }
        }
    }

    private val predictiveBackCallback =
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            @Suppress("NewApi")
            OnBackInvokedCallback { dispatchPresentationBack() }
        } else {
            null
        }

    @Suppress("NewApi")
    private val predictiveBackAnimationCallback =
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
            object : OnBackAnimationCallback {
                override fun onBackStarted(backEvent: BackEvent) {
                    predictiveBackChannel?.invokeMethod("backStarted", null)
                }

                override fun onBackProgressed(backEvent: BackEvent) {
                    predictiveBackChannel?.invokeMethod(
                        "backProgress",
                        mapOf("progress" to backEvent.progress.toDouble()),
                    )
                }

                override fun onBackCancelled() {
                    predictiveBackChannel?.invokeMethod("backCancelled", null)
                }

                override fun onBackInvoked() {
                    dispatchPresentationBack()
                }
            }
        } else {
            null
        }

    override fun onFlutterUiDisplayed() {}

    override fun getTransparencyMode(): TransparencyMode = TransparencyMode.transparent

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        if (!flutterEngine.plugins.has(AppChannelsPlugin::class.java)) {
            flutterEngine.plugins.add(AppChannelsPlugin())
        }
        if (!flutterEngine.plugins.has(SystemAccessPlugin::class.java)) {
            flutterEngine.plugins.add(SystemAccessPlugin())
        }
        displayModeChannel = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            DISPLAY_MODE_CHANNEL,
        ).also { channel ->
            channel.setMethodCallHandler { call, result ->
                when (call.method) {
                    "setHighRefreshRate" -> {
                        highRefreshRateEnabled = call.argument<Boolean>("enabled") ?: true
                        playbackFrameRate = (call.argument<Number>("frameRate")?.toFloat() ?: 0f).coerceAtLeast(0f)
                        playbackWindowRate = (call.argument<Number>("refreshRate")?.toFloat() ?: 0f).coerceAtLeast(0f)
                        val info = applyRefreshRate()
                        lastPublishedDisplayModeInfo = info
                        result.success(info)
                    }

                    "getDisplayModeInfo" -> result.success(displayModeInfo())
                    else -> result.notImplemented()
                }
            }
        }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, APP_CHANNEL).setMethodCallHandler { call, result ->
            when (call.method) {
                "moveToBack" -> result.success(moveTaskToBack(true))
                "isTelevision" -> result.success(isTelevision())
                "setSplashTheme" -> {
                    setSplashTheme(call.argument<String>("mode"))
                    result.success(null)
                }
                "startupInfo" -> result.success(
                    mapOf(
                        "cold" to coldStartTaken.compareAndSet(false, true),
                        "sinceProcessStart" to SystemClock.elapsedRealtime() - Process.getStartElapsedRealtime(),
                    ),
                )
                "reportFullyDrawn" -> {
                    reportFullyDrawn()
                    result.success(null)
                }
                "inputText" -> showTextInput(
                    call.argument<String>("title") ?: "",
                    call.argument<String>("hint") ?: "",
                    call.argument<String>("text") ?: "",
                    call.argument<Number>("remoteInputId")?.toLong(),
                    result,
                    call.argument<Boolean>("multiline") ?: false,
                    call.argument<Number>("maxLength")?.toInt()?.coerceIn(1, 8192),
                )
                "remoteInputText", "remoteInputCommand" -> {
                    val dialog = remoteInputDialog
                    val id = call.argument<Number>("id")?.toLong()
                    if (dialog == null || !dialog.isShowing || id == null || id != remoteInputId ||
                        dialog.window?.decorView?.hasWindowFocus() != true) {
                        result.success(false)
                    } else if (call.method == "remoteInputText") {
                        val value = call.argument<String>("text")
                        if (value == null || value.length > 4096) result.success(false)
                        else {
                            remoteInputEditor?.setText(value)
                            dialog.getButton(AlertDialog.BUTTON_POSITIVE)?.performClick()
                            result.success(true)
                        }
                    } else {
                        val command = call.argument<String>("command")
                        val code = when (command) {
                            "up" -> KeyEvent.KEYCODE_DPAD_UP
                            "down" -> KeyEvent.KEYCODE_DPAD_DOWN
                            "left" -> KeyEvent.KEYCODE_DPAD_LEFT
                            "right" -> KeyEvent.KEYCODE_DPAD_RIGHT
                            "ok" -> KeyEvent.KEYCODE_DPAD_CENTER
                            "back" -> KeyEvent.KEYCODE_BACK
                            else -> null
                        }
                        if (code == null) result.success(false)
                        else {
                            dialog.dispatchKeyEvent(KeyEvent(KeyEvent.ACTION_DOWN, code))
                            dialog.dispatchKeyEvent(KeyEvent(KeyEvent.ACTION_UP, code))
                            result.success(true)
                        }
                    }
                }

                else -> result.notImplemented()
            }
        }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, DEVICE_CONTROLS_CHANNEL).setMethodCallHandler { call, result ->
            when (call.method) {
                "getVolume" -> result.success(mediaVolume())
                "setVolume" -> {
                    setMediaVolume(call.argument<Double>("value") ?: 0.0)
                    result.success(null)
                }

                "getBrightness" -> result.success(windowBrightness())
                "setBrightness" -> {
                    setWindowBrightness((call.argument<Double>("value") ?: 0.5).toFloat())
                    result.success(null)
                }

                "resetBrightness" -> {
                    setWindowBrightness(WindowManager.LayoutParams.BRIGHTNESS_OVERRIDE_NONE)
                    result.success(null)
                }

                "getBattery" -> result.success(batteryLevel())

                else -> result.notImplemented()
            }
        }
        predictiveBackChannel = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            PREDICTIVE_BACK_CHANNEL,
        ).also { channel ->
            channel.setMethodCallHandler { call, result ->
                when (call.method) {
                    "setEnabled" -> {
                        setPredictiveBackEnabled(call.argument<Boolean>("enabled") ?: false)
                        result.success(null)
                    }

                    else -> result.notImplemented()
                }
            }
        }
        applyRefreshRate()
    }

    private fun batteryLevel(): Int? {
        val manager = getSystemService(Context.BATTERY_SERVICE) as? BatteryManager ?: return null
        val level = manager.getIntProperty(BatteryManager.BATTERY_PROPERTY_CAPACITY)
        return if (level in 0..100) level else null
    }

    private fun isTelevision(): Boolean {
        val device = getSharedPreferences("pure_live_device", Context.MODE_PRIVATE)
        if (device.getBoolean("confirmedTelevision", false)) return true
        val uiModeManager = getSystemService(Context.UI_MODE_SERVICE) as? UiModeManager
        @Suppress("DEPRECATION")
        val television = packageManager.hasSystemFeature(PackageManager.FEATURE_LEANBACK) ||
            packageManager.hasSystemFeature(PackageManager.FEATURE_TELEVISION) ||
            (resources.configuration.uiMode and Configuration.UI_MODE_TYPE_MASK) == Configuration.UI_MODE_TYPE_TELEVISION ||
            uiModeManager?.currentModeType == Configuration.UI_MODE_TYPE_TELEVISION
        if (television) device.edit().putBoolean("confirmedTelevision", true).apply()
        return television
    }

    private fun showTextInput(
        title: String,
        hint: String,
        text: String,
        inputId: Long?,
        result: MethodChannel.Result,
        multiline: Boolean = false,
        maxLength: Int? = null,
    ) {
        var answered = false
        fun answer(value: String?) {
            if (answered) return
            answered = true
            if (remoteInputId == inputId) {
                remoteInputId = null
                remoteInputEditor = null
                remoteInputDialog = null
            }
            result.success(value)
        }
        val input = EditText(this).apply {
            setText(text)
            setSelection(text.length)
            this.hint = hint
            isSingleLine = !multiline
            inputType = InputType.TYPE_CLASS_TEXT or (if (multiline) InputType.TYPE_TEXT_FLAG_MULTI_LINE else 0)
            if (multiline) {
                minLines = 3
                this.maxLines = 6
            }
            maxLength?.let { filters = arrayOf(InputFilter.LengthFilter(it)) }
            imeOptions = (if (multiline) EditorInfo.IME_ACTION_NONE else EditorInfo.IME_ACTION_DONE) or EditorInfo.IME_FLAG_NO_EXTRACT_UI
        }
        val padding = TypedValue.applyDimension(TypedValue.COMPLEX_UNIT_DIP, 20f, resources.displayMetrics).toInt()
        val frame = FrameLayout(this).apply {
            setPadding(padding, padding / 2, padding, 0)
            addView(input)
        }
        val dialog = AlertDialog.Builder(this, android.R.style.Theme_DeviceDefault_Dialog_Alert)
            .setTitle(title.ifEmpty { null })
            .setView(frame)
            .setPositiveButton(android.R.string.ok) { _, _ -> answer(input.text.toString()) }
            .setNegativeButton(android.R.string.cancel) { _, _ -> answer(null) }
            .create()
        remoteInputId = inputId
        remoteInputEditor = input
        remoteInputDialog = dialog
        dialog.setOnDismissListener { answer(null) }
        input.setOnEditorActionListener { _, actionId, _ ->
            if (actionId == EditorInfo.IME_ACTION_DONE || actionId == EditorInfo.IME_ACTION_SEARCH ||
                actionId == EditorInfo.IME_ACTION_GO
            ) {
                answer(input.text.toString())
                dialog.dismiss()
                true
            } else {
                false
            }
        }
        dialog.setOnShowListener {
            input.requestFocus()
            input.postDelayed({
                (getSystemService(Context.INPUT_METHOD_SERVICE) as? InputMethodManager)
                    ?.showSoftInput(input, InputMethodManager.SHOW_IMPLICIT)
            }, 120)
        }
        dialog.window?.setSoftInputMode(WindowManager.LayoutParams.SOFT_INPUT_STATE_ALWAYS_VISIBLE)
        try {
            dialog.show()
        } catch (_: RuntimeException) {
            answer(null)
        }
    }

    private fun setSplashTheme(mode: String?) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU) return
        val theme = when (mode) {
            "Light" -> R.style.SplashTheme_Light
            "Dark" -> R.style.SplashTheme_Dark
            else -> 0
        }
        try {
            splashScreen.setSplashScreenTheme(theme)
        } catch (_: RuntimeException) {
            // A vendor build without it.
        }
    }

    private fun mediaVolume(): Double {
        val audio = getSystemService(Context.AUDIO_SERVICE) as AudioManager
        val max = audio.getStreamMaxVolume(AudioManager.STREAM_MUSIC)
        return if (max <= 0) 0.0 else audio.getStreamVolume(AudioManager.STREAM_MUSIC).toDouble() / max
    }

    private fun setMediaVolume(value: Double) {
        val audio = getSystemService(Context.AUDIO_SERVICE) as AudioManager
        val max = audio.getStreamMaxVolume(AudioManager.STREAM_MUSIC)
        val index = kotlin.math.round(value.coerceIn(0.0, 1.0) * max).toInt()
        try {
            audio.setStreamVolume(AudioManager.STREAM_MUSIC, index, 0)
        } catch (_: SecurityException) {
            // Do Not Disturb refuses volume changes.
        }
    }

    private fun windowBrightness(): Double {
        val own = window.attributes.screenBrightness
        if (own >= 0) return own.toDouble()
        return try {
            Settings.System.getInt(contentResolver, Settings.System.SCREEN_BRIGHTNESS) / 255.0
        } catch (_: Settings.SettingNotFoundException) {
            0.5
        }
    }

    private fun setWindowBrightness(value: Float) {
        val attributes = window.attributes
        attributes.screenBrightness =
            if (value < 0) WindowManager.LayoutParams.BRIGHTNESS_OVERRIDE_NONE else value.coerceIn(0.01f, 1f)
        window.attributes = attributes
    }

    private fun dispatchPresentationBack() {
        if (predictiveBackEnabled) {
            predictiveBackChannel?.invokeMethod("backInvoked", null)
        }
    }

    private fun setPredictiveBackEnabled(enabled: Boolean) {
        if (predictiveBackEnabled == enabled) return
        predictiveBackEnabled = enabled
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            if (enabled) registerPredictiveBack() else unregisterPredictiveBack()
        }
    }

    @Suppress("NewApi")
    private fun registerPredictiveBack() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU || predictiveBackRegistered) return
        val callback = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
            predictiveBackAnimationCallback
        } else {
            predictiveBackCallback
        } ?: return
        onBackInvokedDispatcher.registerOnBackInvokedCallback(OnBackInvokedDispatcher.PRIORITY_OVERLAY, callback)
        predictiveBackRegistered = true
    }

    @Suppress("NewApi")
    private fun unregisterPredictiveBack() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU || !predictiveBackRegistered) return
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
            predictiveBackAnimationCallback?.let(onBackInvokedDispatcher::unregisterOnBackInvokedCallback)
        } else {
            predictiveBackCallback?.let(onBackInvokedDispatcher::unregisterOnBackInvokedCallback)
        }
        predictiveBackRegistered = false
    }

    @Deprecated("Hardware Back on vendor builds still arrives here; keep the live room's arbitration.")
    @Suppress("DEPRECATION")
    override fun onBackPressed() {
        if (predictiveBackEnabled) {
            dispatchPresentationBack()
            return
        }
        super.onBackPressed()
    }

    override fun onStart() {
        super.onStart()
        registerDisplayListener()
        scheduleDisplayModeRefresh(delayMillis = 0)
    }

    override fun onResume() {
        super.onResume()
        volumeControlStream = AudioManager.STREAM_MUSIC
        scheduleDisplayModeRefresh(delayMillis = 0)
        if (predictiveBackEnabled && Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            registerPredictiveBack()
        }
    }

    override fun onStop() {
        unregisterDisplayListener()
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) unregisterPredictiveBack()
        super.onStop()
    }

    override fun onDestroy() {
        mainHandler.removeCallbacks(displayModeRefresh)
        displayModeChannel = null
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) unregisterPredictiveBack()
        predictiveBackChannel = null
        super.onDestroy()
    }

    private fun registerDisplayListener() {
        if (displayListenerRegistered) return
        val displayManager = getSystemService(Context.DISPLAY_SERVICE) as DisplayManager
        displayManager.registerDisplayListener(displayListener, mainHandler)
        displayListenerRegistered = true
    }

    private fun unregisterDisplayListener() {
        if (!displayListenerRegistered) return
        val displayManager = getSystemService(Context.DISPLAY_SERVICE) as DisplayManager
        displayManager.unregisterDisplayListener(displayListener)
        displayListenerRegistered = false
        mainHandler.removeCallbacks(displayModeRefresh)
    }

    private fun scheduleDisplayModeRefresh(delayMillis: Long = 160) {
        mainHandler.removeCallbacks(displayModeRefresh)
        mainHandler.postDelayed(displayModeRefresh, delayMillis)
    }

    @Suppress("DEPRECATION")
    private fun activeDisplay(): Display? =
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) display else windowManager.defaultDisplay

    private fun applyRefreshRate(): Map<String, Any> {
        val activeDisplay = activeDisplay() ?: return displayModeInfo()
        val currentMode = activeDisplay.mode
        val compatibleModes = activeDisplay.supportedModes.filter {
            it.physicalWidth == currentMode.physicalWidth && it.physicalHeight == currentMode.physicalHeight
        }
        val topMode = compatibleModes.maxWithOrNull(
            compareBy<Display.Mode> { it.refreshRate }.thenBy { it.modeId },
        ) ?: currentMode
        val playbackMode = playbackWindowRate.takeIf { it > 0f }?.let { rate ->
            compatibleModes.minByOrNull { kotlin.math.abs(it.refreshRate - rate) }
        }
        val playing = playbackFrameRate > 0f
        var surfaceRate = 0f
        var compatibility = Surface.FRAME_RATE_COMPATIBILITY_DEFAULT
        var windowRate = 0f
        when {
            playing && Build.VERSION.SDK_INT >= Build.VERSION_CODES.S -> {
                surfaceRate = playbackFrameRate
                compatibility = Surface.FRAME_RATE_COMPATIBILITY_FIXED_SOURCE
            }

            playing -> windowRate = playbackMode?.refreshRate ?: 0f
            highRefreshRateEnabled && Build.VERSION.SDK_INT >= Build.VERSION_CODES.BAKLAVA -> {
                surfaceRate = topMode.refreshRate
                compatibility = Surface.FRAME_RATE_COMPATIBILITY_AT_LEAST
            }

            highRefreshRateEnabled -> windowRate = topMode.refreshRate
        }
        applySurfaceFrameRate(surfaceRate, compatibility)

        val attributes = window.attributes
        val targetModeId = 0
        if (
            attributes.preferredDisplayModeId != targetModeId ||
            kotlin.math.abs(attributes.preferredRefreshRate - windowRate) > 0.01f
        ) {
            attributes.preferredDisplayModeId = targetModeId
            attributes.preferredRefreshRate = windowRate
            window.attributes = attributes
        }
        val requestedMode = when {
            playing -> playbackMode ?: currentMode
            highRefreshRateEnabled -> topMode
            else -> currentMode
        }
        return displayModeInfo(requestedMode)
    }

    private fun applySurfaceFrameRate(rate: Float, compatibility: Int) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.S) return
        val effectiveCompatibility = if (rate > 0f) compatibility else Surface.FRAME_RATE_COMPATIBILITY_DEFAULT
        fun applyTo(surface: Surface?) {
            if (surface == null || !surface.isValid) return
            try {
                surface.setFrameRate(
                    rate,
                    effectiveCompatibility,
                    Surface.CHANGE_FRAME_RATE_ONLY_IF_SEAMLESS,
                )
            } catch (_: IllegalArgumentException) {
            } catch (_: IllegalStateException) {
            }
        }
        applyTo(flutterSurfaceView()?.holder?.surface)
        applyTo(NativeSurfaceViewHost.activeSurface())
    }

    private fun flutterSurfaceView(): SurfaceView? {
        val root: View = findViewById(FlutterActivity.FLUTTER_VIEW_ID) ?: window.decorView
        return findSurfaceView(root)
    }

    private fun findSurfaceView(view: View): SurfaceView? {
        if (view is SurfaceView) return view
        if (view is ViewGroup) {
            for (index in 0 until view.childCount) {
                findSurfaceView(view.getChildAt(index))?.let { return it }
            }
        }
        return null
    }

    private fun displayModeInfo(preferredMode: Display.Mode? = null): Map<String, Any> {
        val activeDisplay = activeDisplay() ?: return mapOf("enabled" to highRefreshRateEnabled)
        val currentMode = activeDisplay.mode
        val compatibleModes = activeDisplay.supportedModes.filter {
            it.physicalWidth == currentMode.physicalWidth && it.physicalHeight == currentMode.physicalHeight
        }
        val rates = compatibleModes
            .map { it.refreshRate.toDouble() }
            .distinctBy { kotlin.math.round(it * 100).toInt() }
            .sorted()
        val bestMode = preferredMode ?: compatibleModes.maxByOrNull { it.refreshRate } ?: currentMode

        return mapOf(
            "enabled" to highRefreshRateEnabled,
            "currentRefreshRate" to currentMode.refreshRate.toDouble(),
            "maxRefreshRate" to (rates.maxOrNull() ?: currentMode.refreshRate.toDouble()),
            "preferredRefreshRate" to bestMode.refreshRate.toDouble(),
            "supportedRefreshRates" to rates,
            "width" to currentMode.physicalWidth,
            "height" to currentMode.physicalHeight,
            "displayId" to activeDisplay.displayId,
            "preferredDisplayModeId" to window.attributes.preferredDisplayModeId,
            "requestedRefreshRate" to window.attributes.preferredRefreshRate.toDouble(),
        )
    }
}
