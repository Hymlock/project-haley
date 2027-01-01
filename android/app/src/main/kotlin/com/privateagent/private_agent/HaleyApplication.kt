package com.privateagent.private_agent

import android.app.Application
import android.os.Build
import android.webkit.WebView

/**
 * Donor parity with Libreon's OfficeApp: the Office engine runs in its own
 * ":office" process, which must use its own WebView data directory and do no
 * other app start-up work.
 */
class HaleyApplication : Application() {
    override fun onCreate() {
        super.onCreate()
        // A checked move goes into place before anything reads a setting (main process only).
        if (!com.local.haley.agent.HaleyModelHost.processName().contains(":")) HaleyMove.apply(this)
        com.local.haley.agent.HaleyFront.install(this)
        // Office needs Android 12+, so the API 28 process name is always available there.
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P && Application.getProcessName().endsWith(":office")) {
            WebView.setDataDirectorySuffix("office")
        }
        // Day-old temporary audio and captures are wiped, off the start-up path (main process only).
        if (!com.local.haley.agent.HaleyModelHost.processName().contains(":")) {
            com.local.haley.agent.HaleyProgress.clearLeft(this)
            // Every start of her main process: say if the phone kept her from coming back, and
            // reconnect screen control if Android left it switched on but disconnected.
            com.local.haley.agent.HaleyPermissionSetup.tellIfBlocked(this)
            com.local.haley.agent.HaleyScreenRepair.check(this)
            Thread {
                runCatching { com.local.haley.agent.HaleySensorRecord.restoreSound(this) }
                runCatching { HaleyTempSweep.run(this) }
            }.start()
        }
    }
}
