package com.local.haley.agent;

import android.app.PendingIntent;
import android.content.Intent;
import android.os.Build;
import android.service.quicksettings.Tile;
import android.service.quicksettings.TileService;

/**
 * Quick Settings tile "Haley listening": one tap turns the wake phrase on or pauses it.
 *
 * While background wake runs, the tile pauses and resumes it in place. When it is fully off,
 * Android only lets a microphone service start from a screen the owner can see, so the tile
 * records the owner's choice and opens Haley, which starts listening as soon as she is in front.
 */
public final class HaleyListenTile extends TileService {
    @Override public void onStartListening() { show(); }

    @Override public void onClick() {
        // Keep the requested direction through unlock, not a delayed toggle
        // that could reverse a change already made from another surface.
        final boolean pause = HaleyBackgroundWakeService.listening();
        if (isLocked() || HaleyAppControlBridge.locked(this)) {
            unlockAndRun(() -> applyChoice(pause));
        } else {
            applyChoice(pause);
        }
    }

    private void applyChoice(boolean pause) {
        if (HaleyAppControlBridge.locked(this)) return;
        if (pause) {
            if (!HaleyBackgroundWakeService.paused(this)) HaleyBackgroundWakeService.pause(this);
        } else if (!HaleyBackgroundWakeService.listening() && !HaleyBackgroundWakeService.listenAgain(this)) {
            if (HaleyAppControlBridge.locked(this)) return;
            Intent open = HaleyScreen.intent(this);
            if (open != null) {
                open.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK);
                if (Build.VERSION.SDK_INT >= 34) {
                    startActivityAndCollapse(PendingIntent.getActivity(this, 3, open,
                            PendingIntent.FLAG_IMMUTABLE | PendingIntent.FLAG_UPDATE_CURRENT));
                } else {
                    startActivityAndCollapse(open);
                }
            }
        }
        show();
    }

    private void show() {
        Tile tile = getQsTile();
        if (tile == null) return;
        boolean on = HaleyBackgroundWakeService.listening();
        tile.setState(on ? Tile.STATE_ACTIVE : Tile.STATE_INACTIVE);
        tile.setLabel("Haley listening");
        if (Build.VERSION.SDK_INT >= 29) {
            String phase = HaleyBackgroundWakeService.listeningPhase(this);
            tile.setSubtitle(switch (phase) {
                case "LISTENING" -> "Listening";
                case "PAUSED" -> "Tap to resume";
                case "WAITING", "BLOCKED" -> "Waiting";
                default -> "Tap to start";
            });
        }
        tile.updateTile();
    }
}
