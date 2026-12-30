package com.yylxyth.bilinchat

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.BroadcastReceiver
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.net.ConnectivityManager
import android.net.Network
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.PowerManager
import android.provider.Settings
import android.util.Log
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import org.json.JSONObject
import java.io.ByteArrayOutputStream
import java.io.EOFException
import java.io.IOException
import java.io.InputStream
import java.io.OutputStream
import java.net.InetSocketAddress
import java.net.Socket
import java.net.URI
import java.net.URLEncoder
import java.security.SecureRandom
import java.util.Locale
import java.util.concurrent.Executors
import java.util.concurrent.ScheduledExecutorService
import java.util.concurrent.TimeUnit
import javax.net.ssl.SSLSocket
import javax.net.ssl.SSLSocketFactory

private const val TAG = "BilinChatNative"
private const val NATIVE_PREFS = "bilinchat_native"
private const val CHANNEL_SERVICE = "foreground_service"
private const val CHANNEL_MESSAGES = "messages"
private const val SERVICE_NOTIFICATION_ID = 1

class MainActivity : FlutterActivity() {
    private var methodChannel: MethodChannel? = null
    private val mainHandler = Handler(Looper.getMainLooper())
    private var firstResumeHandled = false
    private var initialDeepLink: String? = null

    private fun bilinChatDeepLink(intent: Intent?): String? {
        val uri = intent?.data ?: return null
        if (uri.scheme == "bilinchat") {
            return uri.toString()
        }
        return null
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val link = bilinChatDeepLink(intent)
        if (link != null) {
            initialDeepLink = link
            intent.data = null
        }
        methodChannel = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "bilinchat/platform"
        ).also { channel ->
            channel.setMethodCallHandler { call, result ->
                handlePlatformCall(call, result)
            }
        }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        val link = bilinChatDeepLink(intent)
        if (link != null) {
            intent.data = null
            mainHandler.postDelayed({
                methodChannel?.invokeMethod("deepLink", link)
            }, 150L)
        }
        dispatchPendingNotificationTap(intent, delayMs = 150L)
    }

    override fun onResume() {
        super.onResume()
        BilinChatForegroundService.isActivityForeground = true
        val delay = if (!firstResumeHandled) 1000L else 150L
        firstResumeHandled = true
        dispatchPendingNotificationTap(intent, delayMs = delay)
    }

    override fun onPause() {
        BilinChatForegroundService.isActivityForeground = false
        super.onPause()
    }

    private fun dispatchPendingNotificationTap(source: Intent?, delayMs: Long) {
        if (source == null) return
        if (source.hasExtra("roomId")) {
            val roomId = source.getIntExtra("roomId", 0)
            val kind = source.getStringExtra("kind") ?: "public"
            source.removeExtra("roomId")
            source.removeExtra("kind")
            mainHandler.postDelayed({
                methodChannel?.invokeMethod(
                    "notificationTap",
                    mapOf("roomId" to roomId, "kind" to kind)
                )
            }, delayMs)
            return
        }
        val link = bilinChatDeepLink(source)
        if (link != null) {
            source.data = null
            mainHandler.postDelayed({
                methodChannel?.invokeMethod("deepLink", link)
            }, delayMs)
        }
    }

    private fun handlePlatformCall(call: MethodCall, result: MethodChannel.Result) {
        try {
            when (call.method) {
                "startBilinChatService" -> {
                    val serverUrl = call.argument<String>("serverUrl") ?: ""
                    val token = call.argument<String>("token") ?: ""
                    val deviceId = call.argument<String>("deviceId") ?: ""
                    getSharedPreferences(NATIVE_PREFS, Context.MODE_PRIVATE)
                        .edit()
                        .putString("server_url", serverUrl)
                        .putString("token", token)
                        .putString("device_id", deviceId)
                        .apply()
                    val serviceIntent = Intent(
                        this,
                        BilinChatForegroundService::class.java
                    ).apply {
                        action = BilinChatForegroundService.ACTION_START
                        putExtra("serverUrl", serverUrl)
                        putExtra("token", token)
                        putExtra("deviceId", deviceId)
                    }
                    startForegroundService(serviceIntent)
                    result.success(true)
                }
                "stopBilinChatService" -> {
                    val stopIntent = Intent(
                        this,
                        BilinChatForegroundService::class.java
                    ).apply { action = BilinChatForegroundService.ACTION_STOP }
                    try {
                        startService(stopIntent)
                    } catch (e: Exception) {
                        Log.w(TAG, "stop service via intent failed: ${e.message}")
                    }
                    stopService(Intent(this, BilinChatForegroundService::class.java))
                    result.success(null)
                }
                "isBilinChatServiceRunning" -> {
                    result.success(BilinChatForegroundService.isRunning)
                }
                "syncNotificationFilters" -> {
                    val selfUserId = (call.argument<Number>("selfUserId")?.toLong() ?: 0L)
                    val notify = call.argument<Boolean>("notifyEnabled") ?: true
                    val muted = call.argument<List<String>>("mutedRooms") ?: emptyList()
                    val mentionOnly = call.argument<List<String>>("mentionOnlyRooms") ?: emptyList()
                    getSharedPreferences(NATIVE_PREFS, Context.MODE_PRIVATE)
                        .edit()
                        .putLong("notify_self_user_id", selfUserId)
                        .putBoolean("notify_enabled", notify)
                        .putStringSet("notify_muted_rooms", HashSet(muted))
                        .putStringSet("notify_mention_only_rooms", HashSet(mentionOnly))
                        .apply()
                    result.success(true)
                }
                "isIgnoringBatteryOptimizations" -> {
                    val pm = getSystemService(Context.POWER_SERVICE) as? PowerManager
                    result.success(
                        pm?.isIgnoringBatteryOptimizations(packageName) ?: false
                    )
                }
                "requestIgnoreBatteryOptimizations" -> {
                    try {
                        startActivity(
                            Intent(Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS)
                        )
                    } catch (e: Exception) {
                        Log.w(TAG, "open battery settings failed: ${e.message}")
                    }
                    result.success(null)
                }
                "getInitialLink" -> {
                    val link = initialDeepLink
                    initialDeepLink = null
                    result.success(link)
                }
                "openNotificationSettings" -> {
                    val intent = Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS)
                        .putExtra(Settings.EXTRA_APP_PACKAGE, packageName)
                    try {
                        startActivity(intent)
                    } catch (e: Exception) {
                        try {
                            startActivity(
                                Intent(
                                    Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
                                    Uri.parse("package:$packageName")
                                )
                            )
                        } catch (_: Exception) {
                        }
                    }
                    result.success(null)
                }
                "openOemAutostartSettings" -> {
                    result.success(openOemAutostartSettings())
                }
                "deviceManufacturer" -> {
                    result.success(Build.MANUFACTURER ?: "")
                }
                "setAutoStart" -> {
                    val enabled = call.argument<Boolean>("enabled") ?: false
                    getSharedPreferences(NATIVE_PREFS, Context.MODE_PRIVATE)
                        .edit()
                        .putBoolean("auto_start", enabled)
                        .apply()
                    result.success(enabled)
                }
                "getAutoStart" -> {
                    val enabled = getSharedPreferences(
                        NATIVE_PREFS,
                        Context.MODE_PRIVATE
                    ).getBoolean("auto_start", false)
                    result.success(enabled)
                }
                "playSound", "setCloseToTray", "setupTray", "setTrayMenu" -> {
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        } catch (e: Exception) {
            Log.e(TAG, "channel error for ${call.method}: ${e.message}")
            result.error("BILINCHAT_NATIVE_ERROR", e.message, null)
        }
    }

    private fun openOemAutostartSettings(): Boolean {
        val manufacturer = (Build.MANUFACTURER ?: "").lowercase(Locale.ROOT)
        val candidates = mutableListOf<Pair<String, String>>()
        if (manufacturer.contains("xiaomi") || manufacturer.contains("redmi")) {
            candidates.add(
                "com.miui.securitycenter" to
                    "com.miui.permcenter.autostart.AutoStartManagementActivity"
            )
        }
        if (manufacturer.contains("huawei")) {
            candidates.add(
                "com.huawei.systemmanager" to
                    "com.huawei.systemmanager.startupmgr.ui.StartupNormalAppListActivity"
            )
        }
        if (manufacturer.contains("honor") || manufacturer.contains("hihonor")) {
            candidates.add(
                "com.hihonor.systemmanager" to
                    "com.hihonor.systemmanager.startupmgr.ui.StartupNormalAppListActivity"
            )
            candidates.add(
                "com.huawei.systemmanager" to
                    "com.huawei.systemmanager.startupmgr.ui.StartupNormalAppListActivity"
            )
        }
        if (manufacturer.contains("oppo") || manufacturer.contains("oneplus") ||
            manufacturer.contains("realme")
        ) {
            candidates.add(
                "com.coloros.safecenter" to
                    "com.coloros.safecenter.permission.startup.StartupAppListActivity"
            )
            candidates.add(
                "com.oplus.safecenter" to
                    "com.oplus.safecenter.permission.startup.StartupAppListActivity"
            )
            candidates.add(
                "com.coloros.safecenter" to
                    "com.coloros.safecenter.startupapp.StartupAppListActivity"
            )
        }
        if (manufacturer.contains("vivo") || manufacturer.contains("iqoo")) {
            candidates.add(
                "com.vivo.permissionmanager" to
                    "com.vivo.permissionmanager.activity.BgStartUpManagerActivity"
            )
            candidates.add(
                "com.iqoo.secure" to
                    "com.iqoo.secure.ui.phoneoptimize.AddWhiteListActivity"
            )
        }
        if (manufacturer.contains("samsung")) {
            candidates.add(
                "com.samsung.android.lool" to
                    "com.samsung.android.sm.ui.battery.BatteryActivity"
            )
        }

        for ((pkg, cls) in candidates) {
            try {
                val intent = Intent().apply {
                    component = ComponentName(pkg, cls)
                    addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                }
                startActivity(intent)
                return true
            } catch (_: Exception) {
                // Try next candidate.
            }
        }
        return try {
            startActivity(
                Intent(
                    Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
                    Uri.parse("package:$packageName")
                )
            )
            true
        } catch (_: Exception) {
            false
        }
    }
}

/**
 * Foreground service that keeps the BilinChat user-inbox WebSocket alive in the
 * background, even after the Activity is swiped away from recents.
 *
 * Notification dedup: when MainActivity is foreground, Dart UI handles incoming
 * messages and local notifications; the service only posts notifications while
 * the Activity is in the background / destroyed.
 */
class BilinChatForegroundService : Service() {
    companion object {
        const val ACTION_START = "com.yylxyth.bilinchat.action.START"
        const val ACTION_STOP = "com.yylxyth.bilinchat.action.STOP"

        @Volatile
        var isRunning: Boolean = false

        @Volatile
        var isActivityForeground: Boolean = false
    }

    private val serviceLock = Any()
    @Volatile
    private var shouldRun = false
    private var workerThread: Thread? = null
    private var activeSocket: SimpleInboxWebSocket? = null
    private var scheduler: ScheduledExecutorService? = null
    private var heartbeatFuture: java.util.concurrent.ScheduledFuture<*>? = null
    private var networkCallback: ConnectivityManager.NetworkCallback? = null
    private val recentMessageIds = ArrayDeque<Int>()

    override fun onCreate() {
        super.onCreate()
        createNotificationChannels()
        registerNetworkCallback()
    }

    // The service is only started with startForegroundService/startService and
    // never bound, so there is no binder to hand out.
    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (intent?.action == ACTION_STOP) {
            stopServiceCleanly()
            return START_NOT_STICKY
        }

        val prefs = getSharedPreferences(NATIVE_PREFS, Context.MODE_PRIVATE)
        val serverUrl = intent?.getStringExtra("serverUrl")
            ?: prefs.getString("server_url", null)
        val token = intent?.getStringExtra("token")
            ?: prefs.getString("token", null)
        val deviceId = intent?.getStringExtra("deviceId")
            ?: prefs.getString("device_id", null)
            ?: ""

        if (serverUrl.isNullOrBlank() || token.isNullOrBlank()) {
            stopSelf()
            return START_NOT_STICKY
        }

        prefs.edit()
            .putString("server_url", serverUrl)
            .putString("token", token)
            .putString("device_id", deviceId)
            .apply()

        try {
            startForegroundInternal(buildServiceNotification())
        } catch (e: Exception) {
            Log.e(TAG, "startForeground failed: ${e.message}")
        }

        synchronized(serviceLock) {
            if (workerThread?.isAlive != true) {
                shouldRun = true
                startSupervisorLoop()
            }
        }
        isRunning = true
        return START_STICKY
    }

    override fun onTimeout(startId: Int, fgsType: Int) {
        Log.w(TAG, "dataSync foreground service timeout ($fgsType); stopping.")
        showTimeoutNotification()
        try {
            stopForeground(STOP_FOREGROUND_REMOVE)
        } catch (_: Exception) {
        }
        stopSelf()
        super.onTimeout(startId, fgsType)
    }

    override fun onDestroy() {
        stopServiceCleanly()
        super.onDestroy()
    }

    private fun stopServiceCleanly() {
        synchronized(serviceLock) {
            shouldRun = false
            isRunning = false
            try {
                activeSocket?.close()
            } catch (_: Exception) {
            }
            activeSocket = null
            try {
                heartbeatFuture?.cancel(false)
                scheduler?.shutdownNow()
            } catch (_: Exception) {
            }
            scheduler = null
            workerThread?.interrupt()
            workerThread = null
        }
        isRunning = false
    }

    private fun startSupervisorLoop() {
        val thread = Thread({
            var reconnectDelayMs = 1000L
            while (shouldRun) {
                val prefs = getSharedPreferences(
                    NATIVE_PREFS,
                    Context.MODE_PRIVATE
                )
                val serverUrl = prefs.getString("server_url", "") ?: ""
                val token = prefs.getString("token", "") ?: ""
                val deviceId = prefs.getString("device_id", "") ?: ""

                if (serverUrl.isNotBlank() && token.isNotBlank()) {
                    var socket: SimpleInboxWebSocket? = null
                    try {
                        val ws = SimpleInboxWebSocket(
                            serverUrl = serverUrl,
                            token = token,
                            deviceId = deviceId
                        )
                        socket = ws
                        ws.open()
                        if (!shouldRun) {
                            ws.close()
                            break
                        }
                        synchronized(serviceLock) { activeSocket = ws }
                        reconnectDelayMs = 1000L
                        startHeartbeat(ws)
                        ws.readLoop { text -> onSocketText(text) }
                    } catch (e: Exception) {
                        Log.d(TAG, "inbox socket ended: ${e.message}")
                    } finally {
                        stopHeartbeat()
                        try {
                            socket?.close()
                        } catch (_: Exception) {
                        }
                        synchronized(serviceLock) {
                            if (activeSocket === socket) activeSocket = null
                        }
                    }
                }

                if (!shouldRun) break
                try {
                    val jitter = (Math.random() * 600).toLong()
                    Thread.sleep(reconnectDelayMs + jitter)
                } catch (_: InterruptedException) {
                }
                reconnectDelayMs = (reconnectDelayMs * 2).coerceAtMost(30000L)
            }
            isRunning = false
        }, "BilinChatInboxSupervisor")
        thread.isDaemon = true
        workerThread = thread
        thread.start()
    }

    private fun startHeartbeat(ws: SimpleInboxWebSocket) {
        stopHeartbeat()
        if (scheduler == null || scheduler?.isShutdown == true) {
            scheduler = Executors.newSingleThreadScheduledExecutor { r ->
                Thread(r, "BilinChatHeartbeat")
            }
        }
        heartbeatFuture = scheduler?.scheduleWithFixedDelay({
            try {
                if (shouldRun) ws.sendPing()
            } catch (_: Exception) {
                try {
                    ws.close()
                } catch (_: Exception) {
                }
            }
        }, 25L, 25L, TimeUnit.SECONDS)
    }

    private fun stopHeartbeat() {
        try {
            heartbeatFuture?.cancel(false)
        } catch (_: Exception) {
        }
        heartbeatFuture = null
    }

    private fun onSocketText(text: String) {
        try {
            val json = JSONObject(text)
            if (json.optString("type") != "event" ||
                json.optString("event") != "message"
            ) {
                return
            }
            if (json.optBoolean("own", false)) return
            // UI engine is active in the foreground and handles notifications.
            if (isActivityForeground) return

            // Native prefs written via syncNotificationFilters (correct types).
            // Do NOT read Flutter's StringList/String via getStringSet/getInt,
            // which throw ClassCastException because Flutter encodes lists as
            // base64-prefixed Strings and ints as Long.
            val prefs = getSharedPreferences(NATIVE_PREFS, Context.MODE_PRIVATE)
            if (!readBooleanPref(prefs, "notify_enabled", true)) {
                return
            }

            val room = json.optJSONObject("room")
            val msg = json.optJSONObject("message") ?: return
            val roomId = room?.optInt("id", 0) ?: 0
            if (roomId <= 0) return
            val kind = room?.optString("kind", "public") ?: "public"
            val roomName = room?.optString("name", "") ?: ""
            val msgId = msg.optInt("id", 0)

            val mutedSet = readStringSetPref(prefs, "notify_muted_rooms")
            if (mutedSet.contains("$kind:$roomId") ||
                mutedSet.contains(roomId.toString())
            ) {
                return
            }

            synchronized(recentMessageIds) {
                if (msgId > 0 && recentMessageIds.contains(msgId)) return
                if (msgId > 0) {
                    recentMessageIds.addLast(msgId)
                    if (recentMessageIds.size > 64) recentMessageIds.removeFirst()
                }
            }

            val content = msg.optString("content", "").trim()
            val attachment = msg.optJSONObject("attachment")
            val body = when {
                content.isNotBlank() -> content
                attachment != null -> {
                    val name = attachment.optString("name", "")
                    if (name.isNotBlank()) "[文件] $name" else "[附件]"
                }
                else -> "[新消息]"
            }
            val senderName = msg.optJSONObject("sender")
                ?.optString("displayName", "") ?: ""
            val title = roomName.ifBlank {
                if (senderName.isNotBlank()) senderName else "BilinChat"
            }

            // Honor room-level notify_mode = mention when known via SharedPreferences
            // cache; always notify on direct mentions.
            val mentionAll = msg.optBoolean("mentionAll", false)
            val mentionedIds = msg.optJSONArray("mentionedUserIds")
            val selfId = prefs.getLong("notify_self_user_id", 0L)
            var directMention = false
            if (mentionedIds != null && selfId > 0) {
                for (i in 0 until mentionedIds.length()) {
                    if (mentionedIds.optLong(i, -1L) == selfId) {
                        directMention = true
                        break
                    }
                }
            }
            val mentionsMe = mentionAll || directMention ||
                (kind != "dm" && content.contains("@全体成员"))
            val mentionOnly = readStringSetPref(
                prefs,
                "notify_mention_only_rooms"
            ).contains("$kind:$roomId")
            if (mentionOnly && kind != "dm" && !mentionsMe) return

            showMessageNotification(msgId, roomId, kind, title, body)
        } catch (e: Exception) {
            Log.w(TAG, "parse inbox payload failed: ${e.message}")
        }
    }

    private fun readBooleanPref(
        prefs: android.content.SharedPreferences,
        key: String,
        default: Boolean
    ): Boolean {
        return try {
            prefs.all[key] as? Boolean ?: default
        } catch (_: Exception) {
            default
        }
    }

    private fun readStringSetPref(
        prefs: android.content.SharedPreferences,
        key: String
    ): Set<String> {
        return try {
            val raw = prefs.all[key]
            if (raw is Set<*>) raw.filterIsInstance<String>().toSet() else emptySet()
        } catch (_: Exception) {
            emptySet()
        }
    }

    private fun buildServiceNotification(): Notification {
        val pending = buildMainActivityPendingIntent(0, "public", 0, false)
        return Notification.Builder(this, CHANNEL_SERVICE)
            .setSmallIcon(R.drawable.ic_notification)
            .setContentTitle("BilinChat 正在保持连接")
            .setContentText("后台实时消息接收中")
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .setCategory(Notification.CATEGORY_SERVICE)
            .setContentIntent(pending)
            .build()
    }

    private fun startForegroundInternal(notification: Notification) {
        if (Build.VERSION.SDK_INT >= 34) {
            startForeground(
                SERVICE_NOTIFICATION_ID,
                notification,
                ServiceInfo.FOREGROUND_SERVICE_TYPE_REMOTE_MESSAGING
            )
        } else if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            // remoteMessaging is only available/valid on API 34+.
            startForeground(SERVICE_NOTIFICATION_ID, notification, 0)
        } else {
            startForeground(SERVICE_NOTIFICATION_ID, notification)
        }
    }

    private fun showMessageNotification(
        messageId: Int,
        roomId: Int,
        kind: String,
        title: String,
        body: String
    ) {
        try {
            val pending = buildMainActivityPendingIntent(roomId, kind, messageId, true)
            val notification = Notification.Builder(this, CHANNEL_MESSAGES)
                .setSmallIcon(R.drawable.ic_notification)
                .setContentTitle(title)
                .setContentText(body)
                .setStyle(Notification.BigTextStyle().bigText(body))
                .setAutoCancel(true)
                .setCategory(Notification.CATEGORY_MESSAGE)
                .setContentIntent(pending)
                .build()
            val nm = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
            val notificationId = if (messageId != 0) {
                (messageId and 0x7fffffff) + 1000
            } else {
                (System.currentTimeMillis() and 0x7fffffff).toInt()
            }
            nm.notify(notificationId, notification)
        } catch (e: Exception) {
            Log.w(TAG, "post notification failed: ${e.message}")
        }
    }

    private fun showTimeoutNotification() {
        try {
            val pending = buildMainActivityPendingIntent(0, "public", 987654, false)
            val notification = Notification.Builder(this, CHANNEL_MESSAGES)
                .setSmallIcon(R.drawable.ic_notification)
                .setContentTitle("BilinChat 后台连接已达系统时限")
                .setContentText("点击重新连接并保持后台在线")
                .setStyle(
                    Notification.BigTextStyle().bigText(
                        "Android 对 dataSync 前台服务有单时段时间上限，点击此通知可重新启动后台连接。"
                    )
                )
                .setAutoCancel(true)
                .setContentIntent(pending)
                .build()
            val nm = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
            nm.notify(987654321, notification)
        } catch (_: Exception) {
        }
    }

    private fun buildMainActivityPendingIntent(
        roomId: Int,
        kind: String,
        requestCodeSeed: Int,
        withRoom: Boolean
    ): PendingIntent {
        val intent = Intent(this, MainActivity::class.java).apply {
            flags = Intent.FLAG_ACTIVITY_NEW_TASK or
                Intent.FLAG_ACTIVITY_CLEAR_TOP or
                Intent.FLAG_ACTIVITY_SINGLE_TOP
            if (withRoom) {
                putExtra("roomId", roomId)
                putExtra("kind", kind)
            }
        }
        val requestCode = if (withRoom) {
            (requestCodeSeed and 0x7fffffff) + 1000
        } else {
            0
        }
        return PendingIntent.getActivity(
            this,
            requestCode,
            intent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )
    }

    private fun createNotificationChannels() {
        try {
            val nm = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
            val serviceChannel = NotificationChannel(
                CHANNEL_SERVICE,
                "后台连接服务",
                NotificationManager.IMPORTANCE_LOW
            ).apply {
                description = "保持后台实时消息连接"
                setShowBadge(false)
            }
            val messagesChannel = NotificationChannel(
                CHANNEL_MESSAGES,
                "消息通知",
                NotificationManager.IMPORTANCE_HIGH
            ).apply {
                description = "新聊天消息通知"
                enableVibration(true)
            }
            nm.createNotificationChannel(serviceChannel)
            nm.createNotificationChannel(messagesChannel)
        } catch (e: Exception) {
            Log.w(TAG, "create channels failed: ${e.message}")
        }
    }

    private fun registerNetworkCallback() {
        try {
            val cm = getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager
            val callback = object : ConnectivityManager.NetworkCallback() {
                override fun onAvailable(network: Network) {
                    // Network restored: wake supervisor out of backoff immediately.
                    workerThread?.interrupt()
                    try {
                        activeSocket?.close()
                    } catch (_: Exception) {
                    }
                }
            }
            networkCallback = callback
            cm.registerDefaultNetworkCallback(callback)
        } catch (e: Exception) {
            Log.w(TAG, "register network callback failed: ${e.message}")
        }
    }
}

/**
 * Minimal RFC 6455 text WebSocket client implemented directly on java.net.Socket
 * (TLS via SSLSocket) to avoid external HTTP dependencies. Supports ws:// and
 * wss://, client frame masking, ping/pong, close frames and message assembly.
 */
private class SimpleInboxWebSocket(
    private val serverUrl: String,
    private val token: String,
    private val deviceId: String
) {
    private var socket: Socket? = null
    private var input: InputStream? = null
    private var output: OutputStream? = null
    private val writeLock = Any()
    private val random = SecureRandom()
    @Volatile
    private var closed = false

    @Throws(Exception::class)
    fun open() {
        val normalized = if (serverUrl.contains("://")) serverUrl else "http://$serverUrl"
        val base = URI(normalized)
        val isTls = base.scheme.equals("wss", ignoreCase = true) ||
            base.scheme.equals("https", ignoreCase = true)
        val host = base.host ?: throw IOException("Invalid server host")
        val port = if (base.port != -1) {
            base.port
        } else {
            if (isTls) 443 else 80
        }

        val rawBasePath = (base.path ?: "").trimEnd('/')
        val wsPath = when {
            rawBasePath.endsWith("/api/ws/inbox") -> rawBasePath
            rawBasePath.isEmpty() -> "/api/ws/inbox"
            else -> "$rawBasePath/api/ws/inbox"
        }
        val query = StringBuilder()
        if (deviceId.isNotBlank()) {
            query.append("deviceId=").append(URLEncoder.encode(deviceId, "UTF-8"))
        }
        val fullPath = if (query.isEmpty()) wsPath else "$wsPath?$query"
        val defaultPort = if (isTls) 443 else 80
        val hostHeader = if (port == defaultPort) host else "$host:$port"

        val s: Socket = if (isTls) {
            val sslFactory = SSLSocketFactory.getDefault() as SSLSocketFactory
            val ssl = sslFactory.createSocket() as SSLSocket
            ssl.connect(InetSocketAddress(host, port), 15000)
            val params = ssl.sslParameters
            params.endpointIdentificationAlgorithm = "HTTPS"
            ssl.sslParameters = params
            ssl.startHandshake()
            ssl
        } else {
            val plain = Socket()
            plain.connect(InetSocketAddress(host, port), 15000)
            plain
        }
        s.tcpNoDelay = true
        s.keepAlive = true
        s.soTimeout = 90000
        val inp = s.getInputStream()
        val out = s.getOutputStream()

        val keyBytes = ByteArray(16).also { random.nextBytes(it) }
        val keyB64 = android.util.Base64.encodeToString(
            keyBytes,
            android.util.Base64.NO_WRAP
        )
        val request = StringBuilder()
            .append("GET ").append(fullPath).append(" HTTP/1.1\r\n")
            .append("Host: ").append(hostHeader).append("\r\n")
            .append("Upgrade: websocket\r\n")
            .append("Connection: Upgrade\r\n")
            .append("Sec-WebSocket-Key: ").append(keyB64).append("\r\n")
            .append("Sec-WebSocket-Version: 13\r\n")
            .append("Authorization: Bearer ").append(token).append("\r\n")
        if (deviceId.isNotBlank()) {
            request.append("X-Device-Id: ").append(deviceId).append("\r\n")
        }
        request.append("\r\n")
        out.write(request.toString().toByteArray(Charsets.UTF_8))
        out.flush()

        val headerText = readHttpHeaders(inp)
        val statusLine = headerText.substringBefore("\r\n")
        if (!statusLine.contains(" 101")) {
            try {
                s.close()
            } catch (_: Exception) {
            }
            throw IOException("WebSocket handshake rejected: $statusLine")
        }

        socket = s
        input = inp
        output = out
        closed = false
    }

    @Throws(Exception::class)
    private fun readHttpHeaders(inp: InputStream): String {
        val buffer = ByteArrayOutputStream()
        var state = 0
        while (buffer.size() < 32768) {
            val b = inp.read()
            if (b == -1) throw EOFException("Socket closed during handshake")
            buffer.write(b)
            state = when (state) {
                0 -> if (b == '\r'.code) 1 else 0
                1 -> if (b == '\n'.code) 2 else if (b == '\r'.code) 1 else 0
                2 -> if (b == '\r'.code) 3 else 0
                3 -> if (b == '\n'.code) 4 else 0
                else -> 0
            }
            if (state == 4) break
        }
        if (state != 4) throw IOException("Invalid HTTP headers in handshake")
        return buffer.toString("UTF-8")
    }

    @Throws(Exception::class)
    fun sendPing() {
        sendFrame(0x1, "{\"type\":\"ping\"}".toByteArray(Charsets.UTF_8))
    }

    @Throws(Exception::class)
    private fun sendFrame(opcode: Int, payload: ByteArray) {
        val out = output ?: throw IOException("WebSocket not connected")
        synchronized(writeLock) {
            val len = payload.size
            val mask = ByteArray(4).also { random.nextBytes(it) }
            val header = ByteArrayOutputStream()
            header.write(0x80 or (opcode and 0x0F))
            when {
                len < 126 -> header.write(0x80 or len)
                len <= 0xFFFF -> {
                    header.write(0x80 or 126)
                    header.write((len ushr 8) and 0xFF)
                    header.write(len and 0xFF)
                }
                else -> {
                    header.write(0x80 or 127)
                    val longLen = len.toLong()
                    for (shift in 56 downTo 0 step 8) {
                        header.write(((longLen ushr shift) and 0xFF).toInt())
                    }
                }
            }
            header.write(mask)
            val masked = ByteArray(len)
            for (i in 0 until len) {
                masked[i] = (payload[i].toInt() xor mask[i % 4].toInt()).toByte()
            }
            header.write(masked)
            out.write(header.toByteArray())
            out.flush()
        }
    }

    @Throws(Exception::class)
    fun readLoop(onText: (String) -> Unit) {
        val inp = input ?: throw IOException("WebSocket not connected")
        val pending = ByteArrayOutputStream()
        var currentOpcode = 0

        while (!closed) {
            val b0 = readByteOrThrow(inp)
            val b1 = readByteOrThrow(inp)
            val fin = (b0 and 0x80) != 0
            val opcode = b0 and 0x0F
            val masked = (b1 and 0x80) != 0
            var payloadLen = (b1 and 0x7F).toLong()
            if (payloadLen == 126L) {
                payloadLen = ((readByteOrThrow(inp) shl 8) or
                    readByteOrThrow(inp)).toLong()
            } else if (payloadLen == 127L) {
                var value = 0L
                repeat(8) { value = (value shl 8) or readByteOrThrow(inp).toLong() }
                payloadLen = value
            }
            if (payloadLen < 0 || payloadLen > 16 * 1024 * 1024) {
                throw IOException("Invalid frame length")
            }
            val maskKey = ByteArray(4)
            if (masked) readFully(inp, maskKey, 0, 4)
            val payload = ByteArray(payloadLen.toInt())
            if (payload.isNotEmpty()) {
                readFully(inp, payload, 0, payload.size)
                if (masked) {
                    for (i in payload.indices) {
                        payload[i] = (payload[i].toInt() xor
                            maskKey[i % 4].toInt()).toByte()
                    }
                }
            }

            when (opcode) {
                0x8 -> { // close
                    try {
                        sendFrame(0x8, ByteArray(0))
                    } catch (_: Exception) {
                    }
                    close()
                    return
                }
                0x9 -> sendFrame(0xA, payload) // ping -> pong
                0xA -> Unit // pong
                0x0, 0x1, 0x2 -> {
                    if (opcode != 0x0) {
                        pending.reset()
                        currentOpcode = opcode
                    }
                    pending.write(payload, 0, payload.size)
                    if (fin && currentOpcode == 0x1) {
                        val text = String(
                            pending.toByteArray(),
                            Charsets.UTF_8
                        )
                        pending.reset()
                        onText(text)
                    }
                }
                else -> Unit
            }
        }
    }

    private fun readByteOrThrow(inp: InputStream): Int {
        val b = inp.read()
        if (b == -1) throw EOFException("WebSocket stream closed")
        return b and 0xFF
    }

    private fun readFully(inp: InputStream, buf: ByteArray, off: Int, len: Int) {
        var offset = off
        var remaining = len
        while (remaining > 0) {
            val read = inp.read(buf, offset, remaining)
            if (read == -1) throw EOFException("Unexpected EOF in WebSocket frame")
            offset += read
            remaining -= read
        }
    }

    fun close() {
        closed = true
        try {
            socket?.close()
        } catch (_: Exception) {
        }
        socket = null
    }
}

class BootReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent?) {
        val action = intent?.action ?: return
        if (action != Intent.ACTION_BOOT_COMPLETED &&
            action != "android.intent.action.QUICKBOOT_POWERON"
        ) {
            return
        }
        val prefs = context.getSharedPreferences("bilinchat_native", Context.MODE_PRIVATE)
        val autoStart = prefs.getBoolean("auto_start", false)
        if (!autoStart) return
        val serverUrl = prefs.getString("server_url", null)
        val token = prefs.getString("token", null)
        if (serverUrl.isNullOrBlank() || token.isNullOrBlank()) return

        try {
            val serviceIntent = Intent(
                context,
                BilinChatForegroundService::class.java
            ).apply {
                this.action = BilinChatForegroundService.ACTION_START
            }
            context.startForegroundService(serviceIntent)
        } catch (e: Exception) {
            Log.w(TAG, "boot autostart skipped: ${e.message}")
        }
    }
}
