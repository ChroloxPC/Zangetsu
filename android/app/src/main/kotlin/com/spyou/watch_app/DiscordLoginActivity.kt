package com.spyou.watch_app

import android.annotation.SuppressLint
import android.content.Intent
import android.graphics.Color
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.view.Gravity
import android.view.ViewGroup
import android.webkit.WebChromeClient
import android.webkit.WebResourceRequest
import android.webkit.WebView
import android.webkit.WebViewClient
import android.widget.Button
import android.widget.LinearLayout
import android.widget.TextView
import androidx.activity.OnBackPressedCallback
import androidx.appcompat.app.AppCompatActivity

/**
 * Kizzy-style in-app Discord login WebView supporting both Phone login and
 * Android TV Desktop QR-Code sign-in.
 *
 * Opens `https://discord.com/login` directly and extracts `localStorage.token`
 * once Discord completes authentication and navigates to `/app` or `/channels/`.
 * On Android TV, defaults to Desktop Chrome mode so Discord shows its built-in
 * "Log in with QR Code" panel (no remote typing required).
 */
class DiscordLoginActivity : AppCompatActivity() {

    private lateinit var webView: WebView
    private lateinit var titleView: TextView
    private lateinit var modeBtn: Button
    private lateinit var hintView: TextView

    private val handler = Handler(Looper.getMainLooper())
    private var desktopMode = false
    private var tvMode = false
    private var delivered = false
    private var pageReadyForExtraction = false

    private val tokenPoller = object : Runnable {
        override fun run() {
            if (delivered || isFinishing || isDestroyed) return
            if (pageReadyForExtraction) {
                probeToken()
            }
            handler.postDelayed(this, 700L)
        }
    }

    @SuppressLint("SetJavaScriptEnabled")
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)

        tvMode = intent.getBooleanExtra(EXTRA_TV_MODE, false)
        desktopMode = intent.getBooleanExtra(EXTRA_DESKTOP_MODE, tvMode)

        val root = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setBackgroundColor(Color.parseColor("#111214"))
            layoutParams = ViewGroup.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                ViewGroup.LayoutParams.MATCH_PARENT,
            )
        }

        val topBar = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setBackgroundColor(Color.parseColor("#1E1F22"))
            val padH = dp(14)
            val padV = dp(10)
            setPadding(padH, padV, padH, padV)
        }

        titleView = TextView(this).apply {
            setTextColor(Color.WHITE)
            textSize = 15f
            layoutParams = LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f)
        }

        modeBtn = Button(this).apply {
            isFocusable = true
            isAllCaps = false
            textSize = 12f
            setOnClickListener {
                desktopMode = !desktopMode
                applyWebViewMode()
                webView.loadUrl(DISCORD_LOGIN_URL)
            }
        }

        val closeBtn = Button(this).apply {
            text = "Cancel"
            isFocusable = true
            isAllCaps = false
            textSize = 12f
            setOnClickListener {
                setResult(RESULT_CANCELED)
                finish()
            }
        }

        topBar.addView(titleView)
        topBar.addView(modeBtn)
        topBar.addView(closeBtn)

        hintView = TextView(this).apply {
            setBackgroundColor(Color.parseColor("#2B2D31"))
            setTextColor(Color.parseColor("#B5BAC1"))
            textSize = 12f
            val padH = dp(14)
            val padV = dp(8)
            setPadding(padH, padV, padH, padV)
        }

        webView = WebView(this).apply {
            layoutParams = LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                0,
                1f,
            )
            settings.javaScriptEnabled = true
            settings.domStorageEnabled = true
            settings.databaseEnabled = true
            settings.setSupportZoom(true)
            settings.builtInZoomControls = false
            webChromeClient = WebChromeClient()
            webViewClient = object : WebViewClient() {
                override fun shouldOverrideUrlLoading(
                    view: WebView,
                    request: WebResourceRequest,
                ): Boolean {
                    checkUrlForAuth(request.url?.toString())
                    return false
                }

                override fun doUpdateVisitedHistory(
                    view: WebView,
                    url: String?,
                    isReload: Boolean,
                ) {
                    super.doUpdateVisitedHistory(view, url, isReload)
                    checkUrlForAuth(url)
                }

                override fun onPageFinished(view: WebView, url: String?) {
                    super.onPageFinished(view, url)
                    checkUrlForAuth(url)
                }
            }
        }

        root.addView(topBar)
        root.addView(hintView)
        root.addView(webView)
        setContentView(root)

        onBackPressedDispatcher.addCallback(
            this,
            object : OnBackPressedCallback(true) {
                override fun handleOnBackPressed() {
                    if (webView.canGoBack()) {
                        webView.goBack()
                    } else {
                        setResult(RESULT_CANCELED)
                        finish()
                    }
                }
            },
        )

        applyWebViewMode()
        webView.loadUrl(DISCORD_LOGIN_URL)
        handler.postDelayed(tokenPoller, 1000L)
    }

    private fun applyWebViewMode() {
        val defaultUa = android.webkit.WebSettings.getDefaultUserAgent(this)
        if (desktopMode) {
            webView.settings.userAgentString = DESKTOP_USER_AGENT
            webView.settings.useWideViewPort = true
            webView.settings.loadWithOverviewMode = true
            webView.setInitialScale(if (tvMode) 75 else 65)
            titleView.text = if (tvMode) "Discord QR Login (TV)" else "Discord QR / Desktop Login"
            modeBtn.text = "Mobile View"
            hintView.text =
                "Scan the QR code with Discord on your phone (User Settings → Scan QR Code) or sign in below."
        } else {
            // Motorola WebKit UA breaks Discord web detection (same fix as dead8309/Kizzy).
            webView.settings.userAgentString =
                if (Build.MANUFACTURER.equals("motorola", ignoreCase = true)) {
                    SAMSUNG_USER_AGENT
                } else {
                    defaultUa
                }
            webView.settings.useWideViewPort = false
            webView.settings.loadWithOverviewMode = false
            webView.setInitialScale(0)
            titleView.text = "Sign in to Discord"
            modeBtn.text = "QR / Desktop"
            hintView.text =
                "Sign in directly on Discord. Switch to QR / Desktop if you prefer scanning a QR code."
        }
    }

    private fun checkUrlForAuth(url: String?) {
        if (url.isNullOrBlank()) return
        val lower = url.lowercase()
        val isAuthenticatedRoute =
            lower.contains("discord.com/app") || lower.contains("discord.com/channels")
        pageReadyForExtraction = isAuthenticatedRoute
        if (isAuthenticatedRoute && !delivered) {
            probeToken()
        }
    }

    private fun probeToken() {
        if (delivered || isFinishing || isDestroyed) return
        webView.evaluateJavascript(JS_EXTRACT_TOKEN) { raw ->
            if (delivered) return@evaluateJavascript
            val cleaned = cleanJsString(raw)
            if (cleaned.length >= 20 && !cleaned.contains(' ')) {
                delivered = true
                val result = Intent().putExtra(EXTRA_TOKEN, cleaned)
                setResult(RESULT_OK, result)
                finish()
            }
        }
    }

    private fun cleanJsString(raw: String?): String {
        if (raw == null || raw == "null") return ""
        var s = raw.trim()
        // evaluateJavascript JSON-encodes strings, and localStorage stores tokens quoted.
        while (s.length >= 2 &&
            ((s.startsWith("\"") && s.endsWith("\"")) ||
                (s.startsWith("'") && s.endsWith("'")))
        ) {
            s = s.substring(1, s.length - 1).trim()
        }
        s = s.replace("\\\"", "").replace("\"", "").trim()
        return s
    }

    private fun dp(value: Int): Int =
        (value * resources.displayMetrics.density).toInt()

    override fun onDestroy() {
        handler.removeCallbacks(tokenPoller)
        webView.stopLoading()
        webView.destroy()
        super.onDestroy()
    }

    companion object {
        const val EXTRA_TV_MODE = "tv_mode"
        const val EXTRA_DESKTOP_MODE = "desktop_mode"
        const val EXTRA_TOKEN = "token"

        private const val DISCORD_LOGIN_URL = "https://discord.com/login"
        private const val DESKTOP_USER_AGENT =
            "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 " +
                "(KHTML, like Gecko) Chrome/134.0.0.0 Safari/537.36"
        private const val SAMSUNG_USER_AGENT =
            "Mozilla/5.0 (Linux; Android 14; SM-S921U; Build/UP1A.231005.007) " +
                "AppleWebKit/537.36 (KHTML, like Gecko) Chrome/129.0.0.0 Mobile Safari/537.36"

        private const val JS_EXTRACT_TOKEN =
            "(function(){" +
                "try{" +
                "var p=location.pathname||'';" +
                "if(p.indexOf('/channels')!==0&&p.indexOf('/app')!==0)return '';" +
                "var i=document.createElement('iframe');" +
                "document.body.appendChild(i);" +
                "var t=(i.contentWindow&&i.contentWindow.localStorage)?i.contentWindow.localStorage.getItem('token'):null;" +
                "i.remove();" +
                "if(!t&&window.localStorage)t=window.localStorage.getItem('token');" +
                "return t||'';" +
                "}catch(e){return '';}" +
            "})();"
    }
}
