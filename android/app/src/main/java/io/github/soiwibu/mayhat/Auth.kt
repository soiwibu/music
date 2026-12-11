package io.github.soiwibu.mayhat

import android.accounts.Account
import android.app.Activity
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.util.Log
import com.google.android.gms.auth.GoogleAuthUtil
import com.google.android.gms.auth.api.identity.AuthorizationRequest
import com.google.android.gms.auth.api.identity.AuthorizationResult
import com.google.android.gms.auth.api.identity.Identity
import com.google.android.gms.common.api.ApiException
import com.google.android.gms.common.api.CommonStatusCodes
import com.google.android.gms.common.api.Scope
import org.json.JSONObject
import java.net.HttpURLConnection
import java.net.URL
import java.net.URLEncoder

/**
 * Google does not allow its sign-in page inside an app's web view. So when the web app goes to Google's page
 * (accounts.google.com/o/oauth2/v2/auth), the app asks Android's own Google sign-in for the same permission
 * (see Drive files) and gives the page the answer in the same form Google's page would: #access_token=...&state=...
 * The web app itself does not know the difference.
 */
object Auth {
    private const val DRIVE_RO = "https://www.googleapis.com/auth/drive.readonly"
    private const val DRIVE = "https://www.googleapis.com/auth/drive"
    /** the only permissions the page may ask for: see Drive files, or also change them (Favorites write the rating) */
    private val ALLOWED = setOf(DRIVE_RO, DRIVE)
    private var scopes = listOf(DRIVE_RO)
    const val RC = 4242
    private val main = Handler(Looper.getMainLooper())

    private var state = ""
    private var quiet = false
    private var running = false
    private var startedAt = 0L
    private var lastToken = ""
    private var granted = ""

    fun isGoogleSignIn(u: Uri) = u.scheme == "https" && u.host == "accounts.google.com" && (u.path ?: "").startsWith("/o/oauth2")

    fun start(ctx: Context, u: Uri) {
        if (running && System.currentTimeMillis() - startedAt < 120_000) return
        state = u.getQueryParameter("state") ?: ""
        quiet = u.getQueryParameter("prompt") == "none"
        // ask for what the page asked for (it names more only when it needs more), never anything outside ALLOWED
        scopes = (u.getQueryParameter("scope") ?: "").split(' ', '+').filter { it in ALLOWED }.distinct().ifEmpty { listOf(DRIVE_RO) }
        val hint = u.getQueryParameter("login_hint")
        running = true
        startedAt = System.currentTimeMillis()
        Log.i(WebHost.TAG, "sign-in asked (quiet=$quiet, scopes=${scopes.joinToString(" ") { it.substringAfterLast('/') }})")
        Thread {
            // a pass the page asks again for is old or was refused: let Google's cache forget it so a fresh one comes
            val old = lastToken
            if (old.isNotEmpty()) try { GoogleAuthUtil.clearToken(ctx.applicationContext, old) } catch (e: Throwable) {}
            main.post { ask(ctx.applicationContext, hint) }
        }.start()
    }

    private fun ask(ctx: Context, hint: String?) {
        val b = AuthorizationRequest.builder().setRequestedScopes(scopes.map { Scope(it) })
        if (!hint.isNullOrBlank() && hint.contains("@")) b.setAccount(Account(hint, "com.google"))
        Identity.getAuthorizationClient(ctx).authorize(b.build())
            .addOnSuccessListener { r ->
                if (r.hasResolution()) {
                    val act = WebHost.activity
                    if (quiet || act == null || !act.onScreen) { finish(error = "interaction_required"); return@addOnSuccessListener }
                    try {
                        act.startIntentSenderForResult(r.pendingIntent!!.intentSender, RC, null, 0, 0, 0)
                    } catch (e: Throwable) { Log.w(WebHost.TAG, "sign-in screen", e); finish(error = "interaction_required") }
                } else got(r)
            }
            .addOnFailureListener { e ->
                Log.w(WebHost.TAG, "sign-in failed", e)
                val code = (e as? ApiException)?.statusCode ?: -1
                finish(error = when (code) {
                    CommonStatusCodes.DEVELOPER_ERROR -> "android_client"
                    CommonStatusCodes.NETWORK_ERROR -> "network"
                    CommonStatusCodes.CANCELED -> "access_denied"
                    else -> "android_$code"
                })
            }
    }

    /** back from Google's own screen (account picker / allow) */
    fun onResult(act: Activity, resultCode: Int, data: Intent?) {
        if (!running) return
        if (resultCode != Activity.RESULT_OK || data == null) { finish(error = "access_denied"); return }
        try { got(Identity.getAuthorizationClient(act).getAuthorizationResultFromIntent(data)) }
        catch (e: Throwable) { Log.w(WebHost.TAG, "sign-in result", e); finish(error = "access_denied") }
    }

    private fun got(r: AuthorizationResult) {
        val tok = r.accessToken
        if (tok.isNullOrEmpty()) { finish(error = "token"); return }
        if (!r.grantedScopes.contains(DRIVE_RO) && !r.grantedScopes.contains(DRIVE)) { finish(error = "scope") ; return }
        lastToken = tok
        granted = r.grantedScopes.filter { it in ALLOWED || it.startsWith("https://www.googleapis.com/auth/") }.joinToString(" ")
        // how long this pass still lasts (Android may hand back one it already had)
        Thread {
            var secs = 3000L
            try {
                // the pass goes in the request body, not the address (addresses end up in logs more easily)
                val c = URL("https://oauth2.googleapis.com/tokeninfo").openConnection() as HttpURLConnection
                c.connectTimeout = 8000; c.readTimeout = 8000
                c.requestMethod = "POST"; c.doOutput = true
                c.setRequestProperty("Content-Type", "application/x-www-form-urlencoded")
                c.outputStream.use { it.write(("access_token=" + URLEncoder.encode(tok, "UTF-8")).toByteArray()) }
                if (c.responseCode == 200) {
                    val j = JSONObject(c.inputStream.bufferedReader().use { it.readText() })
                    secs = j.optString("expires_in", "3000").toLongOrNull() ?: 3000L
                }
                c.disconnect()
            } catch (e: Throwable) {}
            main.post { finish(token = tok, seconds = secs.coerceIn(60, 3600)) }
        }.start()
    }

    private fun finish(token: String? = null, seconds: Long = 0, error: String? = null) {
        if (!running) return
        running = false
        val f = StringBuilder()
        if (token != null) {
            f.append("access_token=").append(enc(token)).append("&token_type=Bearer&expires_in=").append(seconds)
                .append("&scope=").append(enc(granted.ifEmpty { DRIVE_RO }))
        } else f.append("error=").append(enc(error ?: "unknown"))
        f.append("&state=").append(enc(state))
        Log.i(WebHost.TAG, "sign-in done: " + (if (token != null) "ok ${seconds}s" else error))
        WebHost.authResult(f.toString())
    }

    private fun enc(s: String) = URLEncoder.encode(s, "UTF-8")
}
