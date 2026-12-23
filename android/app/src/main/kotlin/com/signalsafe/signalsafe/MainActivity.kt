package com.signalsafe.signalsafe

import android.app.Activity
import android.content.ActivityNotFoundException
import android.content.Context
import android.content.Intent
import android.speech.RecognizerIntent
import android.hardware.Sensor
import android.hardware.SensorEvent
import android.hardware.SensorEventListener
import android.hardware.SensorManager
import android.view.Surface
import io.flutter.plugin.common.EventChannel
import android.os.Build
import android.telephony.SubscriptionManager
import android.telephony.TelephonyManager
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    private val community by lazy { org.signalsafe.field.Community(this) }

    override fun onRequestPermissionsResult(requestCode: Int, permissions: Array<out String>, grantResults: IntArray) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (Build.VERSION.SDK_INT >= 31) community.permissionsResult(requestCode)
    }
    private val startupTime = android.os.SystemClock.elapsedRealtime()
    private var firstDisplay = true

    override fun onFlutterUiDisplayed() {
        super.onFlutterUiDisplayed()
        if (firstDisplay) {
            firstDisplay = false
            val ms = android.os.SystemClock.elapsedRealtime() - startupTime
            android.util.Log.d("SignalSafeStartup", "activity-to-flutter ${ms}ms")
        }
    }

    override fun onRestart() {
        val start = android.os.SystemClock.elapsedRealtime()
        super.onRestart()
        window.decorView.postOnAnimation {
            val ms = android.os.SystemClock.elapsedRealtime() - start
            android.util.Log.d("SignalSafeStartup", "restart-to-vsync ${ms}ms")
        }
    }

    private val sensors by lazy { getSystemService(Context.SENSOR_SERVICE) as SensorManager }
    private var headingSink: EventChannel.EventSink? = null
    private var voiceResult: MethodChannel.Result? = null
    private val voiceRequest = 0x5356

    // Use the installed speech provider's UI. It owns microphone permission
    // and audio capture; SignalSafe receives only the recognized text.
    @Suppress("DEPRECATION")
    private fun recognizePlace(result: MethodChannel.Result) {
        if (voiceResult != null) {
            result.error("busy", "Speech recognition is already open", null)
            return
        }
        val intent = Intent(RecognizerIntent.ACTION_RECOGNIZE_SPEECH).apply {
            putExtra(RecognizerIntent.EXTRA_LANGUAGE_MODEL, RecognizerIntent.LANGUAGE_MODEL_FREE_FORM)
            putExtra(RecognizerIntent.EXTRA_PROMPT, "Say a place name")
            putExtra(RecognizerIntent.EXTRA_MAX_RESULTS, 3)
        }
        voiceResult = result
        try {
            startActivityForResult(intent, voiceRequest)
        } catch (e: ActivityNotFoundException) {
            voiceResult = null
            result.error("unavailable", "No speech recognition app installed", null)
        } catch (e: SecurityException) {
            voiceResult = null
            result.error("permission", "Speech recognition is not permitted", null)
        } catch (e: Exception) {
            voiceResult = null
            result.error("failed", "Could not open speech recognition", null)
        }
    }

    @Deprecated("Activity result API is used by FlutterActivity")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode != voiceRequest) return
        val result = voiceResult ?: return
        voiceResult = null
        when (resultCode) {
            Activity.RESULT_CANCELED -> result.success(null)
            Activity.RESULT_OK -> {
                val text = data?.getStringArrayListExtra(RecognizerIntent.EXTRA_RESULTS)
                    ?.firstOrNull { it.isNotBlank() }
                    ?.trim()
                if (text.isNullOrEmpty()) result.error("no_match", "No speech recognized", null)
                else result.success(text)
            }
            else -> result.error("failed", "Speech recognition failed", null)
        }
    }

    private var historyChannel: MethodChannel? = null
    override fun onDestroy() {
        if (HistorySync.listener === historyChannel) HistorySync.listener = null
        if (isFinishing && Build.VERSION.SDK_INT >= 31) community.stopNavigation()
        voiceResult?.success(null)
        voiceResult = null
        super.onDestroy()
    }
    private val compass = object : SensorEventListener {
        private val matrix = FloatArray(9)
        private val screen = FloatArray(9)
        private val orientation = FloatArray(3)

        override fun onAccuracyChanged(sensor: Sensor?, accuracy: Int) {}
        override fun onSensorChanged(event: SensorEvent) {
            if (event.accuracy == SensorManager.SENSOR_STATUS_UNRELIABLE) return
            SensorManager.getRotationMatrixFromVector(matrix, event.values)
            @Suppress("DEPRECATION")
            val (x, y) = when (windowManager.defaultDisplay.rotation) {
                Surface.ROTATION_90 -> SensorManager.AXIS_Y to SensorManager.AXIS_MINUS_X
                Surface.ROTATION_180 -> SensorManager.AXIS_MINUS_X to SensorManager.AXIS_MINUS_Y
                Surface.ROTATION_270 -> SensorManager.AXIS_MINUS_Y to SensorManager.AXIS_X
                else -> SensorManager.AXIS_X to SensorManager.AXIS_Y
            }
            SensorManager.remapCoordinateSystem(matrix, x, y, screen)
            SensorManager.getOrientation(screen, orientation)
            headingSink?.success(Math.toDegrees(orientation[0].toDouble()))
        }
    }

    private fun startCompass() {
        if (headingSink == null) return
        val sensor = sensors.getDefaultSensor(Sensor.TYPE_ROTATION_VECTOR) ?: return
        sensors.registerListener(compass, sensor, SensorManager.SENSOR_DELAY_UI)
    }

    override fun onResume() {
        super.onResume()
        startCompass()
    }

    override fun onPause() {
        sensors.unregisterListener(compass)
        super.onPause()
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        historyChannel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "signalsafe/history").also { channel ->
            channel.setMethodCallHandler { call, result ->
                if (call.method == "start") HistorySync.start(applicationContext, channel, result)
                else if (call.method == "regions")
                    HistorySync.prepare(applicationContext, call.arguments<List<Int>>() ?: emptyList(), result)
                else result.notImplemented()
            }
        }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "signalsafe/community")
            .setMethodCallHandler(community)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "signalsafe/task")
            .setMethodCallHandler { call, result ->
                if (call.method == "background") {
                    result.success(moveTaskToBack(true))
                } else {
                    result.notImplemented()
                }
            }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "signalsafe/drive")
            .setMethodCallHandler { call, result ->
                if (call.method != "requestNotification") {
                    result.notImplemented()
                } else {
                    val permission = "android.permission.POST_NOTIFICATIONS"
                    if (Build.VERSION.SDK_INT >= 33 &&
                        checkSelfPermission(permission) != android.content.pm.PackageManager.PERMISSION_GRANTED) {
                        requestPermissions(arrayOf(permission), 0x5357)
                    }
                    result.success(null)
                }
            }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "signalsafe/voice_search")
            .setMethodCallHandler { call, result ->
                if (call.method == "recognize") recognizePlace(result)
                else result.notImplemented()
            }
        EventChannel(flutterEngine.dartExecutor.binaryMessenger, "signalsafe/heading")
            .setStreamHandler(object : EventChannel.StreamHandler {
                override fun onListen(arguments: Any?, events: EventChannel.EventSink) {
                    headingSink = events
                    startCompass()
                }
                override fun onCancel(arguments: Any?) {
                    headingSink = null
                    sensors.unregisterListener(compass)
                }
            })
        // Which network the SIM belongs to. Needs no permission: Android
        // gives the SIM's network code, name and country to every app. It's
        // read from the SIM card itself, so Wi-Fi on or mobile data off
        // doesn't change it.
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "signalsafe/sim")
            .setMethodCallHandler { call, result ->
                if (call.method != "info") {
                    result.notImplemented()
                    return@setMethodCallHandler
                }
                try {
                    var tm = getSystemService(Context.TELEPHONY_SERVICE) as TelephonyManager
                    // On a dual-SIM phone, read the SIM that carries mobile
                    // data: that's the network whose signal matters on the
                    // road. Still no permission needed.
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
                        val dataSub = SubscriptionManager.getDefaultDataSubscriptionId()
                        if (dataSub != SubscriptionManager.INVALID_SUBSCRIPTION_ID) {
                            tm = tm.createForSubscriptionId(dataSub)
                        }
                    }
                    val ready = tm.simState == TelephonyManager.SIM_STATE_READY
                    result.success(
                        mapOf(
                            "simCode" to if (ready) tm.simOperator else null,
                            "simName" to if (ready) tm.simOperatorName else null,
                            "simCountry" to if (ready) tm.simCountryIso else null,
                            // Where the phone is now (differs when roaming).
                            "networkCountry" to tm.networkCountryIso,
                            "networkCode" to tm.networkOperator,
                            "networkName" to tm.networkOperatorName,
                        )
                    )
                } catch (e: Exception) {
                    result.success(null)
                }
            }
    }
}
