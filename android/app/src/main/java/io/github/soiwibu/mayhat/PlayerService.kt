package io.github.soiwibu.mayhat

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.ServiceInfo
import android.media.AudioDeviceCallback
import android.media.AudioDeviceInfo
import android.media.AudioManager
import android.media.MediaMetadata
import android.media.session.MediaSession
import android.media.session.PlaybackState
import android.net.wifi.WifiManager
import android.os.Build
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.PowerManager
import android.os.SystemClock
import android.util.Log
import android.view.KeyEvent

/**
 * The always-there player: a small foreground service with the media notification (also the player in the quick
 * settings / notification shade). It stays while the app's process lives, playing or not. Its buttons go to the web app.
 */
class PlayerService : Service() {
    companion object {
        const val CHANNEL = "player"
        const val NOTE_ID = 1
        const val A_START = "start"
        const val A_PLAY = "play"
        const val A_PAUSE = "pause"
        const val A_NEXT = "next"
        const val A_PREV = "prev"
        const val A_REPOST = "repost"

        var me: PlayerService? = null
            private set
        private val main = Handler(Looper.getMainLooper())
        private var refreshQueued = false

        fun start(ctx: Context) {
            try { ctx.startForegroundService(Intent(ctx, PlayerService::class.java).setAction(A_START)) }
            catch (e: Throwable) { Log.w(WebHost.TAG, "service start", e) }
        }

        /** something changed: update the notification (at most ~6 times a second) */
        fun refresh() {
            if (refreshQueued) return
            refreshQueued = true
            main.postDelayed({ refreshQueued = false; me?.update() }, 150)
        }

        fun soundChanged() { me?.keepAwake() }

        /** test builds: how often the page reported something, and how often the notification was really re-posted */
        @Volatile var updates = 0
        @Volatile var notifies = 0

        fun intent(ctx: Context, action: String): PendingIntent =
            PendingIntent.getForegroundService(ctx, action.hashCode(), Intent(ctx, PlayerService::class.java).setAction(action),
                PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)

        fun openApp(ctx: Context): PendingIntent =
            PendingIntent.getActivity(ctx, 1, Intent(ctx, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP),
                PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)

        fun channel(ctx: Context) {
            val nm = ctx.getSystemService(NotificationManager::class.java)
            if (nm.getNotificationChannel(CHANNEL) != null) return
            val c = NotificationChannel(CHANNEL, "Trình phát nhạc", NotificationManager.IMPORTANCE_LOW)
            c.description = "Bài đang phát và nút điều khiển"
            c.setShowBadge(false)
            c.setSound(null, null)
            c.enableVibration(false)
            c.lockscreenVisibility = Notification.VISIBILITY_PUBLIC
            nm.createNotificationChannel(c)
        }

        /** the notification (with or without a running session: after a restart on new Android it is shown before the service may run) */
        fun build(ctx: Context, token: MediaSession.Token?): Notification {
            channel(ctx)
            val playing = Now.playing
            val title = Now.title.ifEmpty { ctx.getString(R.string.app_name) }
            val sub = listOf(Now.artist, Now.album).filter { it.isNotEmpty() }.joinToString(" - ")
                .ifEmpty { if (Now.title.isEmpty()) "Chạm để mở app" else "" }
            val style = Notification.MediaStyle().setShowActionsInCompactView(0, 1, 2)
            if (token != null) style.setMediaSession(token)
            val b = Notification.Builder(ctx, CHANNEL)
                .setSmallIcon(if (Build.VERSION.SDK_INT >= 33) R.drawable.ic_blank else R.drawable.ic_note)
                .setContentTitle(title)
                .setContentText(sub)
                .setContentIntent(openApp(ctx))
                .setDeleteIntent(intent(ctx, A_REPOST))
                .setOngoing(true)
                .setShowWhen(false)
                .setOnlyAlertOnce(true)
                .setVisibility(Notification.VISIBILITY_PUBLIC)
                .setCategory(Notification.CATEGORY_TRANSPORT)
                .setStyle(style)
                .addAction(Notification.Action.Builder(android.graphics.drawable.Icon.createWithResource(ctx, R.drawable.ic_prev), "Bài trước", intent(ctx, A_PREV)).build())
                .addAction(if (playing)
                    Notification.Action.Builder(android.graphics.drawable.Icon.createWithResource(ctx, R.drawable.ic_pause), "Tạm dừng", intent(ctx, A_PAUSE)).build()
                    else Notification.Action.Builder(android.graphics.drawable.Icon.createWithResource(ctx, R.drawable.ic_play), "Phát", intent(ctx, A_PLAY)).build())
                .addAction(Notification.Action.Builder(android.graphics.drawable.Icon.createWithResource(ctx, R.drawable.ic_next), "Bài sau", intent(ctx, A_NEXT)).build())
            Card.of(Now.art)?.let { b.setLargeIcon(it) }
            if (Build.VERSION.SDK_INT >= 31) b.setForegroundServiceBehavior(Notification.FOREGROUND_SERVICE_IMMEDIATE)
            return b.build()
        }
    }

    private lateinit var session: MediaSession
    private lateinit var audio: AudioManager
    private var wake: PowerManager.WakeLock? = null
    private var wifi: WifiManager.WifiLock? = null
    private var noisyOn = false
    private var lastMetaKey = ""
    private var foreground = false
    /** when a Bluetooth audio device last connected (elapsedRealtime) */
    private var btAt = 0L
    private var devicesFrom = 0L // (Android first lists the devices already there: those are not new connections)
    private val BT_QUIET_MS = 10_000L
    private val devices = object : AudioDeviceCallback() {
        override fun onAudioDevicesAdded(added: Array<out AudioDeviceInfo>) {
            val bt = added.any { it.isSink && (it.type == AudioDeviceInfo.TYPE_BLUETOOTH_A2DP || it.type == AudioDeviceInfo.TYPE_BLUETOOTH_SCO ||
                (Build.VERSION.SDK_INT >= 31 && (it.type == AudioDeviceInfo.TYPE_BLE_HEADSET || it.type == AudioDeviceInfo.TYPE_BLE_SPEAKER))) }
            val now = SystemClock.elapsedRealtime()
            if (bt && now - devicesFrom > 1000) btAt = now
            // headphones just came on (wired, USB or Bluetooth): never let them start loud
            val ears = added.any { it.isSink && it.type in EARS || (Build.VERSION.SDK_INT >= 31 && it.isSink && it.type == AudioDeviceInfo.TYPE_BLE_HEADSET) }
            if (ears && now - devicesFrom > 1000) earsOn()
        }
    }
    private val EARS = setOf(AudioDeviceInfo.TYPE_WIRED_HEADSET, AudioDeviceInfo.TYPE_WIRED_HEADPHONES, AudioDeviceInfo.TYPE_USB_HEADSET,
        AudioDeviceInfo.TYPE_BLUETOOTH_A2DP, AudioDeviceInfo.TYPE_BLUETOOTH_SCO)

    /** Headphones connected: if the music volume is above a safe level, bring it down to it (never up). Android moves the
     *  sound over and Bluetooth sets its own remembered volume a moment later, so it is checked right away and again. */
    fun earsOn() {
        Log.i(WebHost.TAG, "headphones connected: checking the volume")
        safeVolume(); main.postDelayed({ safeVolume() }, 800); main.postDelayed({ safeVolume() }, 2500)
    }
    private fun safeVolume() {
        try {
            val max = audio.getStreamMaxVolume(AudioManager.STREAM_MUSIC)
            val cap = Math.max(1, Math.round(max * SAFE_SHARE))
            val v = audio.getStreamVolume(AudioManager.STREAM_MUSIC)
            if (v > cap) {
                audio.setStreamVolume(AudioManager.STREAM_MUSIC, cap, AudioManager.FLAG_SHOW_UI)
                Log.i(WebHost.TAG, "volume lowered for headphones: $v -> $cap of $max")
            }
        } catch (e: Throwable) { Log.w(WebHost.TAG, "safe volume", e) }
    }
    private val SAFE_SHARE = 0.4f

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onCreate() {
        super.onCreate()
        me = this
        audio = getSystemService(AudioManager::class.java)
        session = MediaSession(this, "MayHat")
        session.setCallback(object : MediaSession.Callback() {
            override fun onPlay() = WebHost.act("play")
            // Cars and some Bluetooth speakers send "play" by themselves the moment they connect. The user's rule: music
            // starts only when they press Play. So a bare PLAY key right after a Bluetooth audio device connects is ignored;
            // a real headset tap (play/pause key) and the notification's button still work.
            override fun onMediaButtonEvent(i: Intent): Boolean {
                @Suppress("DEPRECATION")
                val k = i.getParcelableExtra<KeyEvent>(Intent.EXTRA_KEY_EVENT)
                if (k != null && k.keyCode == KeyEvent.KEYCODE_MEDIA_PLAY && !Now.playing && SystemClock.elapsedRealtime() - btAt < BT_QUIET_MS) {
                    if (k.action == KeyEvent.ACTION_DOWN) Log.i(WebHost.TAG, "play key right after a Bluetooth device connected: ignored")
                    return true
                }
                return super.onMediaButtonEvent(i)
            }
            override fun onPause() = WebHost.act("pause")
            override fun onStop() = WebHost.act("pause")
            override fun onSkipToNext() = WebHost.act("nexttrack")
            override fun onSkipToPrevious() = WebHost.act("previoustrack")
            override fun onSeekTo(pos: Long) {
                Now.positionMs = pos; if (Now.positionAt != 0L) Now.positionAt = SystemClock.elapsedRealtime()
                update()
                WebHost.act("seekto", pos / 1000.0)
            }
        })
        devicesFrom = SystemClock.elapsedRealtime()
        try { audio.registerAudioDeviceCallback(devices, main) } catch (e: Throwable) { Log.w(WebHost.TAG, "devices", e) }
        session.setSessionActivity(openApp(this))
        session.isActive = true
        val pm = getSystemService(PowerManager::class.java)
        wake = pm.newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "MayHat:play").apply { setReferenceCounted(false) }
        @Suppress("DEPRECATION")
        wifi = (applicationContext.getSystemService(WIFI_SERVICE) as WifiManager)
            .createWifiLock(if (Build.VERSION.SDK_INT >= 29) WifiManager.WIFI_MODE_FULL_LOW_LATENCY else WifiManager.WIFI_MODE_FULL_HIGH_PERF, "MayHat:play")
            .apply { setReferenceCounted(false) }
        Log.i(WebHost.TAG, "player service up")
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        goForeground()
        when (intent?.action) {
            A_PLAY -> WebHost.act("play")
            A_PAUSE -> WebHost.act("pause")
            A_NEXT -> WebHost.act("nexttrack")
            A_PREV -> WebHost.act("previoustrack")
        }
        return START_STICKY
    }

    private fun goForeground() {
        val n = buildMine()
        if (!foreground) {
            try {
                if (Build.VERSION.SDK_INT >= 29) startForeground(NOTE_ID, n, ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PLAYBACK)
                else startForeground(NOTE_ID, n)
                foreground = true
            } catch (e: Throwable) {
                // Android did not let it start in the foreground now (e.g. right after the phone restarted on Android 15):
                // the notification is shown anyway, and the next button press starts it properly.
                Log.w(WebHost.TAG, "foreground refused", e)
                try { getSystemService(NotificationManager::class.java).notify(NOTE_ID, n) } catch (_: Throwable) {}
                main.post { stopSelf() }
            }
        } else getSystemService(NotificationManager::class.java).notify(NOTE_ID, n)
        lastNoteKey = ""
        updateSession()
    }

    private fun buildMine() = build(this, session.sessionToken)

    /** what the notification shows; while a song plays only its position changes, and that goes to the media session alone */
    private var lastNoteKey = ""
    fun update() {
        updateSession()
        updates++
        val key = Card.version.toString() + "\u0000" + Now.title + "\u0000" + Now.artist + "\u0000" + Now.album + "\u0000" +
            Now.playing + "\u0000" + System.identityHashCode(Now.art)
        // re-posting the same notification (with its big picture) on every position report cost a trip to Android each time
        if (key == lastNoteKey) return
        lastNoteKey = key
        notifies++
        try { getSystemService(NotificationManager::class.java).notify(NOTE_ID, buildMine()) } catch (e: Throwable) { Log.w(WebHost.TAG, "notify", e) }
    }

    private fun updateSession() {
        val key = Card.version.toString() + "\u0000" + Now.title + "\u0000" + Now.artist + "\u0000" + Now.album + "\u0000" + Now.durationMs + "\u0000" + System.identityHashCode(Now.art)
        if (key != lastMetaKey) {
            lastMetaKey = key
            val m = MediaMetadata.Builder()
                .putString(MediaMetadata.METADATA_KEY_TITLE, Now.title.ifEmpty { getString(R.string.app_name) })
                .putString(MediaMetadata.METADATA_KEY_ARTIST, Now.artist)
                .putString(MediaMetadata.METADATA_KEY_ALBUM, Now.album)
                .putLong(MediaMetadata.METADATA_KEY_DURATION, Now.durationMs)
            Card.of(Now.art)?.let { m.putBitmap(MediaMetadata.METADATA_KEY_ALBUM_ART, it) }
            session.setMetadata(m.build())
        }
        val st = if (Now.playing) PlaybackState.STATE_PLAYING else if (Now.title.isEmpty()) PlaybackState.STATE_STOPPED else PlaybackState.STATE_PAUSED
        var actions = PlaybackState.ACTION_PLAY or PlaybackState.ACTION_PAUSE or PlaybackState.ACTION_PLAY_PAUSE or
            PlaybackState.ACTION_SKIP_TO_NEXT or PlaybackState.ACTION_SKIP_TO_PREVIOUS or PlaybackState.ACTION_STOP
        if (Now.durationMs > 0 && WebHost.handlers.contains("seekto")) actions = actions or PlaybackState.ACTION_SEEK_TO
        session.setPlaybackState(PlaybackState.Builder()
            .setActions(actions)
            .setState(st, Now.positionNow().coerceAtLeast(0), if (Now.playing) Now.rate else 0f, SystemClock.elapsedRealtime())
            .build())
    }

    /** while sound plays (or songs are being saved), keep the phone and Wi-Fi from sleeping, and stop when headphones are pulled */
    fun keepAwake() {
        val sounding = Now.sounding
        val busyLeft = 180_000L - (SystemClock.elapsedRealtime() - Now.lastNet)
        val on = sounding || (WebHost.alive && busyLeft > 0)
        try {
            if (on) { if (wake?.isHeld != true) wake?.acquire(4 * 60 * 60 * 1000L); if (wifi?.isHeld != true) wifi?.acquire() }
            else { if (wake?.isHeld == true) wake?.release(); if (wifi?.isHeld == true) wifi?.release() }
        } catch (e: Throwable) { Log.w(WebHost.TAG, "wake", e) }
        main.removeCallbacks(recheck)
        if (!sounding && on) main.postDelayed(recheck, busyLeft + 1000)
        // Sound focus (another app starts playing, a phone call): the WebView takes and handles it itself, like Chrome.
        // Asking for it here as well took it away from the page, which then paused right after starting.
        noisy(sounding)
    }

    private val recheck = Runnable { keepAwake() }

    private val noisyRx = object : BroadcastReceiver() {
        override fun onReceive(c: Context?, i: Intent?) { if (i?.action == AudioManager.ACTION_AUDIO_BECOMING_NOISY && Now.playing) WebHost.act("pause") }
    }

    private fun noisy(on: Boolean) {
        if (on == noisyOn) return
        noisyOn = on
        try {
            if (on) {
                if (Build.VERSION.SDK_INT >= 33) registerReceiver(noisyRx, IntentFilter(AudioManager.ACTION_AUDIO_BECOMING_NOISY), RECEIVER_NOT_EXPORTED)
                else registerReceiver(noisyRx, IntentFilter(AudioManager.ACTION_AUDIO_BECOMING_NOISY))
            } else unregisterReceiver(noisyRx)
        } catch (_: Throwable) {}
    }

    override fun onDestroy() {
        me = null
        noisy(false)
        try { audio.unregisterAudioDeviceCallback(devices) } catch (_: Throwable) {}
        try { wake?.release(); wifi?.release() } catch (_: Throwable) {}
        session.release()
        super.onDestroy()
    }
}
