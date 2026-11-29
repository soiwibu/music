package io.github.soiwibu.mayhat

import android.app.Application
import android.content.ComponentCallbacks2

class App : Application() {
    override fun onCreate() {
        super.onCreate()
        WebHost.init(this)
        Now.load(this)
    }

    // Android asks for memory back: if the screen part sits unused in the background, let it go now instead of later.
    override fun onTrimMemory(level: Int) {
        super.onTrimMemory(level)
        if (level >= ComponentCallbacks2.TRIM_MEMORY_BACKGROUND) WebHost.releaseSoon(0)
    }
}
