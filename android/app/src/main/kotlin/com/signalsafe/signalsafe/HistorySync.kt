package com.signalsafe.signalsafe

import android.app.job.*
import android.content.ComponentName
import android.content.Context
import android.net.ConnectivityManager
import android.net.Network
import android.os.Handler
import android.os.Looper
import android.util.AtomicFile
import android.util.Base64
import io.flutter.plugin.common.MethodChannel
import java.io.ByteArrayOutputStream
import java.io.File
import java.net.HttpURLConnection
import java.net.URL
import java.util.concurrent.Executors

class HistorySync : JobService() {
    companion object {
        private const val URL_BASE = "https://kpuzcbwuhvngebbixgbc.supabase.co/functions/v1/coverage-history"
        private const val PERIODIC = 5701
        private const val ONCE = 5702
        private val worker = Executors.newSingleThreadExecutor()
        private val main = Handler(Looper.getMainLooper())
        private val key = Base64.decode(HistoryPackage.KEY, Base64.DEFAULT)
        private var observing = false
        var listener: MethodChannel? = null

        private fun schedule(c: Context) {
            val scheduler = c.getSystemService(JobScheduler::class.java) ?: return
            fun job(id: Int) = JobInfo.Builder(id, ComponentName(c, HistorySync::class.java))
                .setRequiredNetworkType(JobInfo.NETWORK_TYPE_ANY).setPersisted(true)
            if (scheduler.getPendingJob(PERIODIC) == null)
                scheduler.schedule(job(PERIODIC).setPeriodic(6 * 3600000L).build())
            if (scheduler.getPendingJob(ONCE) == null)
                scheduler.schedule(job(ONCE).build())
        }

        private fun file(c: Context) = AtomicFile(File(c.noBackupFilesDir, "history-v1.bin"))
        private fun bundled(c: Context) = c.assets.open("flutter_assets/assets/history/version.txt")
            .bufferedReader().use { it.readText().trim().toLong() }

        private fun cached(c: Context): Pair<Long,ByteArray?> {
            val base = bundled(c)
            return try {
                val bytes = file(c).readFully()
                val version = HistoryPackage.verify(bytes, key)
                if (version > base) version to bytes else base to null
            } catch (_: Exception) { base to null }
        }

        fun start(c: Context, channel: MethodChannel, reply: MethodChannel.Result) {
            listener = channel
            worker.execute {
                val bytes = runCatching { cached(c).second }.getOrNull()
                val raw = bytes?.copyOfRange(8, bytes.size-384)
                main.post { reply.success(raw) }
                runCatching { schedule(c) }
                if (!observing) runCatching {
                    c.getSystemService(ConnectivityManager::class.java)!!.registerDefaultNetworkCallback(
                        object : ConnectivityManager.NetworkCallback() {
                            override fun onAvailable(network: Network) {
                                worker.execute { runCatching { schedule(c) } }
                            }
                        })
                    observing = true
                }
            }
        }

        private fun regionFile(c: Context, id: Int) =
            AtomicFile(File(c.noBackupFilesDir, "history-region-$id.bin"))

        private fun read(c: Context, id: Int): RegionalPackage? =
            runCatching { RegionalPackage(regionFile(c,id).readFully(),id,key) }.getOrNull()

        fun prepare(c: Context, ids: List<Int>, reply: MethodChannel.Result) {
            val prefs = c.getSharedPreferences("history-regions", MODE_PRIVATE)
            val valid = ids.distinct().filter { it in 233..1848 && it%100 in 33..48 }.take(64)
            val recent = prefs.getString("watch","")!!.split(",").mapNotNull { it.toIntOrNull() }
            prefs.edit().putString("watch",(valid+recent).distinct().take(64).joinToString(",")).apply()
            // Reads use a separate executor and a shared file lock. An offline
            // route never waits for an unrelated network request.
            reader.execute {
                val local = mutableMapOf<String,ByteArray>()
                for (id in valid) synchronized(lock) {
                    read(c,id)?.let { local[id.toString()] = it.raw }
                }
                main.post { reply.success(local) }
                val scheduler = c.getSystemService(JobScheduler::class.java)
                runCatching { schedule(c) }
                if (scheduler != null && valid.isNotEmpty()) worker.execute {
                    runCatching { refresh(c,valid) }.onFailure { runCatching { schedule(c) } }
                }
            }
        }

        private val reader = Executors.newSingleThreadExecutor()
        private val lock = Any()

        private fun update(c: Context) {
            val prefs = c.getSharedPreferences("history-regions", MODE_PRIVATE)
            val ids = prefs.getString("watch","")!!.split(",").mapNotNull { it.toIntOrNull() }
            refresh(c,ids)
        }

        private fun refresh(c: Context, ids: List<Int>) {
            val prefs = c.getSharedPreferences("history-regions", MODE_PRIVATE)
            val start = System.currentTimeMillis()
            if (start-prefs.getLong("blocked",0) in 0L..21599999L) return
            for (id in ids) {
                val now = System.currentTimeMillis()
                if (now-start > 70000) throw java.io.IOException("Retry remaining regions")
                if (now-prefs.getLong("checked-$id",0) in 0L..21599999L) continue
                val version = synchronized(lock) { read(c,id)?.version ?: 0L }
                val conn = URL("$URL_BASE?region=$id&version=$version").openConnection() as HttpURLConnection
                conn.connectTimeout = 6000
                conn.readTimeout = 12000
                conn.useCaches = false
                try {
                    when (conn.responseCode) {
                        204,304 -> Unit
                        200 -> {
                            val out = ByteArrayOutputStream()
                            conn.inputStream.use { input ->
                                val buf = ByteArray(16384)
                                while (true) {
                                    val n = input.read(buf)
                                    if (n < 0) break
                                    require(out.size()+n <= 4000000)
                                    out.write(buf,0,n)
                                }
                            }
                            val bytes = out.toByteArray()
                            val pkg = RegionalPackage(bytes,id,key)
                            require(pkg.version >= version)
                            if (pkg.version > version) {
                                synchronized(lock) {
                                    val disk = regionFile(c,id)
                                    val stream = disk.startWrite()
                                    try {
                                        stream.write(bytes)
                                        disk.finishWrite(stream)
                                    } catch (e: Exception) {
                                        disk.failWrite(stream)
                                        throw e
                                    }
                                    main.post { listener?.invokeMethod("regions",mapOf(id.toString() to pkg.raw)) }
                                }
                            }
                        }
                        429 -> {
                            prefs.edit().putLong("blocked",now).apply()
                            return
                        }
                        else -> error("Region unavailable")
                    }
                    prefs.edit().putLong("checked-$id",now).apply()
                } finally { conn.disconnect() }
            }
        }
    }

    private val active = mutableMapOf<Int,JobParameters>()
    override fun onStartJob(params: JobParameters): Boolean {
        active[params.jobId] = params
        worker.execute {
            val retry = runCatching { update(applicationContext) }.isFailure
            main.post {
                if (active[params.jobId] === params) {
                    active.remove(params.jobId)
                    jobFinished(params,retry)
                }
            }
        }
        return true
    }

    override fun onStopJob(params: JobParameters): Boolean {
        active.remove(params.jobId)
        return true
    }
}
