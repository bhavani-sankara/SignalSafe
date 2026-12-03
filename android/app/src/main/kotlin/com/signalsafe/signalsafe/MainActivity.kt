package com.signalsafe.signalsafe

import android.content.Context
import android.os.Build
import android.telephony.SubscriptionManager
import android.telephony.TelephonyManager
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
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
