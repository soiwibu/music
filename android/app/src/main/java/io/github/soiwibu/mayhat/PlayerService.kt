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
import android.media.AudioAttributes
import android.media.AudioFocusRequest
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

        private var me: PlayerService? = null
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
                .setSmallIcon(R.drawable.ic_note)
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
            Now.art?.let { b.setLargeIcon(it) }
            if (Build.VERSION.SDK_INT >= 31) b.setForegroundServiceBehavior(Notification.FOREGROUND_SERVICE_IMMEDIATE)
            return b.build()
        }
    }

    private lateinit var session: MediaSession
    private lateinit var audio: AudioManager
    private var focus: AudioFocusRequest? = null
    private var hasFocus = false
    private var resumeOnGain = false
    private var wake: PowerManager.WakeLock? = null
    private var wifi: WifiManager.WifiLock? = null
    private var noisyOn = false
    private var lastMetaKey = ""
    private var foreground = false

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onCreate() {
        super.onCreate()
        me = this
        audio = getSystemService(AudioManager::class.java)
        session = MediaSession(this, "MayHat")
        session.setCallback(object : MediaSession.Callback() {
            override fun onPlay() = WebHost.act("play")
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
        updateSession()
    }

    private fun buildMine() = build(this, session.sessionToken)

    fun update() {
        updateSession()
        try { getSystemService(NotificationManager::class.java).notify(NOTE_ID, buildMine()) } catch (e: Throwable) { Log.w(WebHost.TAG, "notify", e) }
    }

    private fun updateSession() {
        val key = Now.title + "\u0000" + Now.artist + "\u0000" + Now.album + "\u0000" + Now.durationMs + "\u0000" + System.identityHashCode(Now.art)
        if (key != lastMetaKey) {
            lastMetaKey = key
            val m = MediaMetadata.Builder()
                .putString(MediaMetadata.METADATA_KEY_TITLE, Now.title.ifEmpty { getString(R.string.app_name) })
                .putString(MediaMetadata.METADATA_KEY_ARTIST, Now.artist)
                .putString(MediaMetadata.METADATA_KEY_ALBUM, Now.album)
                .putLong(MediaMetadata.METADATA_KEY_DURATION, Now.durationMs)
            Now.art?.let { m.putBitmap(MediaMetadata.METADATA_KEY_ALBUM_ART, it) }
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

    /** while sound plays (or songs are being saved), keep the phone and Wi-Fi from sleeping; take the sound focus */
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
        if (sounding) { takeFocus(); noisy(true) } else noisy(false)
    }

    private val recheck = Runnable { keepAwake() }

    private fun takeFocus() {
        if (hasFocus) return
        val r = focus ?: AudioFocusRequest.Builder(AudioManager.AUDIOFOCUS_GAIN)
            .setAudioAttributes(AudioAttributes.Builder().setUsage(AudioAttributes.USAGE_MEDIA).setContentType(AudioAttributes.CONTENT_TYPE_MUSIC).build())
            .setOnAudioFocusChangeListener({ ch -> onFocus(ch) }, main)
            .build().also { focus = it }
        hasFocus = audio.requestAudioFocus(r) == AudioManager.AUDIOFOCUS_REQUEST_GRANTED
        resumeOnGain = false
    }

    private fun onFocus(change: Int) {
        when (change) {
            AudioManager.AUDIOFOCUS_LOSS -> { hasFocus = false; resumeOnGain = false; focus?.let { audio.abandonAudioFocusRequest(it) }; if (Now.playing) WebHost.act("pause") }
            AudioManager.AUDIOFOCUS_LOSS_TRANSIENT -> { if (Now.playing) { resumeOnGain = true; WebHost.act("pause") } }
            AudioManager.AUDIOFOCUS_GAIN -> { hasFocus = true; if (resumeOnGain) { resumeOnGain = false; WebHost.act("play") } }
            // LOSS_TRANSIENT_CAN_DUCK: Android turns us down by itself
        }
    }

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
        try { wake?.release(); wifi?.release() } catch (_: Throwable) {}
        focus?.let { audio.abandonAudioFocusRequest(it) }
        session.release()
        super.onDestroy()
    }
}
