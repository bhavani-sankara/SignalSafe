package com.signalsafe.signalsafe

import android.content.Context
import android.telephony.TelephonyManager
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        // Which network the SIM belongs to. Needs no permission: Android
        // gives the SIM's network code, name and country to every app.
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "signalsafe/sim")
            .setMethodCallHandler { call, result ->
                if (call.method != "info") {
                    result.notImplemented()
                    return@setMethodCallHandler
                }
                try {
                    val tm = getSystemService(Context.TELEPHONY_SERVICE) as TelephonyManager
                    val ready = tm.simState == TelephonyManager.SIM_STATE_READY
                    result.success(
                        mapOf(
                            "simCode" to if (ready) tm.simOperator else null,
                            "simName" to if (ready) tm.simOperatorName else null,
                            "simCountry" to if (ready) tm.simCountryIso else null,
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
