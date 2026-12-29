package com.local.haley.agent;

import android.app.KeyguardManager;
import android.app.PendingIntent;
import android.content.Context;
import android.content.Intent;
import android.os.Build;
import android.os.Handler;
import android.os.Looper;
import android.service.quicksettings.Tile;
import android.service.quicksettings.TileService;

import com.privateagent.private_agent.AgentAccessibilityService;

/** Quick Settings tile "Circle to search": the shade goes up and the screen under it stands still, as if it was asked for by voice. */
public final class HaleyCircleTile extends TileService {
    @Override public void onStartListening() {
        Tile tile = getQsTile();
        if (tile == null) return;
        tile.setState(Tile.STATE_INACTIVE);
        tile.setLabel("Circle to search");
        tile.updateTile();
    }

    @Override public void onClick() {
        if (isLocked()) unlockAndRun(this::circle); else circle();
    }

    private static boolean unlocked(Context context) {
        KeyguardManager keyguard = context.getSystemService(KeyguardManager.class);
        return keyguard != null && !keyguard.isDeviceLocked() && !keyguard.isKeyguardLocked();
    }

    private void circle() {
        if (!unlocked(this)) return;
        AgentAccessibilityService screen = AgentAccessibilityService.Companion.getInstance();
        if (screen != null && HaleyAssistantService.ready()) {
            screen.shadeAway();
            final Context app = getApplicationContext();
            new Handler(Looper.getMainLooper()).postDelayed(
                    () -> {
                        if (unlocked(app)) {
                            HaleyAssistantSessionService.inputDone(app, "circle to search", 0, null);
                        }
                    }, 450);
            return;
        }
        Intent open = HaleyScreen.intent(this);
        if (open == null) return;
        open.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK);
        if (Build.VERSION.SDK_INT >= 34) {
            startActivityAndCollapse(PendingIntent.getActivity(this, 4, open,
                    PendingIntent.FLAG_IMMUTABLE | PendingIntent.FLAG_UPDATE_CURRENT));
        } else {
            startActivityAndCollapse(open);
        }
    }
}
