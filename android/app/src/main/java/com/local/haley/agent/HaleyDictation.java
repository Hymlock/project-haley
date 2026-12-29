package com.local.haley.agent;

import android.content.BroadcastReceiver;
import android.content.Context;
import android.content.Intent;
import android.content.IntentFilter;
import android.content.pm.PackageManager;
import android.os.Handler;
import android.os.Looper;
import android.os.SystemClock;
import android.view.accessibility.AccessibilityNodeInfo;

import com.privateagent.private_agent.AgentAccessibilityService;

import java.util.ArrayDeque;
import java.util.ArrayList;
import java.util.Deque;
import java.util.List;
import java.util.Map;
import java.util.function.Consumer;

/**
 * Dictation into the box the owner's cursor is in, in whatever app (owner, Dec 13). Every phrase is
 * typed as it is heard, never sent, and the words are kept nowhere but in that box. Not into a
 * password, card or code box, not on Android's own permission pages, not while locked. Another app
 * coming to the front pauses it until "continue here": words said meanwhile are dropped, not saved up.
 */
final class HaleyDictation {
    /** The wake card it runs in. */
    interface Host {
        HaleyVisibleVoice.Engine engine();
        boolean unlocked();
        /** The strip's words, and null once it is over. */
        void strip(String words);
        /** Over: what to say. */
        void over(String say);
    }

    static final String OFF = "Turn on Haley Screen Control in Permissions and I can type what you say.";
    private static final long QUIET_MS = 120_000;

    private final Context context;
    private final Host host;
    private final Handler main = new Handler(Looper.getMainLooper());
    private boolean on, anywhere;
    private String app, label = "", why = "";
    private long heardAt;
    private int words, refused;

    /** One box written in: what it held before, and what dictation left in it. */
    private static final class Box {
        final AccessibilityNodeInfo node;
        final String before;
        String after;
        Box(AccessibilityNodeInfo node, String before) { this.node = node; this.before = this.after = before; }
    }
    private final List<Box> boxes = new ArrayList<>();
    /** The phrases typed into the last box, newest first. */
    private final Deque<String> typed = new ArrayDeque<>();

    HaleyDictation(Context context, Host host) { this.context = context; this.host = host; }

    boolean on() { return on; }

    /** False when Screen Control is off (then say {@link #OFF}). */
    boolean start() {
        if (AgentAccessibilityService.Companion.getInstance() == null) return false;
        on = true;
        app = null;
        anywhere = false;
        words = refused = 0;
        boxes.clear();
        typed.clear();
        heardAt = SystemClock.elapsedRealtime();
        IntentFilter off = new IntentFilter(Intent.ACTION_SCREEN_OFF);
        if (android.os.Build.VERSION.SDK_INT >= 33) context.registerReceiver(screenOff, off, Context.RECEIVER_NOT_EXPORTED);
        else context.registerReceiver(screenOff, off);
        HaleyVisibleVoice.Engine e = host.engine();
        if (e != null) e.unnamed(true); // what is dictated is never written to a log
        host.strip("Dictating");
        main.postDelayed(begin, 600);
        return true;
    }

    /** Once the card has let go of the keyboard and the app under it has its cursor back. */
    private final Runnable begin = () -> {
        if (!on()) return;
        boolean ready = look() != null;
        if (!on()) return;
        say((ready ? "Dictating." : "Go to the box you want and I'll type there.") + " Say stop dictating when you are done.");
        main.postDelayed(this.tick, 1000);
    };

    private final BroadcastReceiver screenOff = new BroadcastReceiver() {
        @Override public void onReceive(Context c, Intent i) { end("I stopped dictating when the screen went off."); }
    };

    private final Runnable tick = new Runnable() {
        @Override public void run() {
            if (!on) return;
            if (!host.unlocked()) { end("I stopped dictating when the phone locked."); return; }
            if (SystemClock.elapsedRealtime() - heardAt > QUIET_MS) { end("I stopped dictating after two quiet minutes."); return; }
            HaleyVisibleVoice.Engine e = host.engine();
            if (e != null) { e.waitFor(60_000); e.keepAlive(); }
            look();
            main.postDelayed(this, 1000);
        }
    };

    /** The box to type into now, or null with the reason on the strip. */
    private AccessibilityNodeInfo look() {
        AgentAccessibilityService screen = AgentAccessibilityService.Companion.getInstance();
        if (screen == null) { end("Haley Screen Control went off, so I stopped dictating."); return null; }
        AgentAccessibilityService.Dictated found = screen.dictationBox();
        why = found.getWhy();
        AccessibilityNodeInfo box = found.getNode();
        if (box != null && app != null && !app.equals(found.getApp()) && !anywhere) {
            why = "Paused: you are in " + name(found.getApp()) + " now. Say continue here.";
            box = null;
        }
        if (box != null) {
            if (!found.getApp().equals(app)) { app = found.getApp(); label = name(app); typed.clear(); }
            anywhere = false;
        }
        host.strip(box != null ? "Dictating into " + label : why);
        return box;
    }

    private String name(String pkg) {
        try {
            PackageManager pm = context.getPackageManager();
            return pm.getApplicationLabel(pm.getApplicationInfo(pkg, 0)).toString();
        } catch (PackageManager.NameNotFoundException gone) { return "this app"; }
    }

    /** One finished phrase. */
    void heard(String raw) {
        if (!on) return;
        heardAt = SystemClock.elapsedRealtime();
        HaleyDictationWords.Step step = HaleyDictationWords.parse(raw);
        if (step.kind() == HaleyDictationWords.Kind.STOP) { end(done()); return; }
        if (step.kind() == HaleyDictationWords.Kind.CONTINUE) { anywhere = true; look(); return; }
        AccessibilityNodeInfo node = look();
        if (!on) return;
        if (node == null) { if (step.stop()) end(done()); return; }
        AgentAccessibilityService screen = AgentAccessibilityService.Companion.getInstance();
        switch (step.kind()) {
            case TEXT -> { if (!step.text().isEmpty()) type(screen, node, step.text()); }
            case SCRATCH -> {
                String last = typed.poll();
                if (last == null) host.strip("There is nothing of mine to take out here.");
                else if (!erase(screen, node, last)) { typed.clear(); host.strip("The text changed, so I left it."); }
            }
            case DELETE_WORD -> {
                String last = typed.poll();
                if (last == null) { host.strip("There is nothing of mine to take out here."); break; }
                int cut = last.length() - HaleyDictationWords.lastWord(last);
                if (!erase(screen, node, last.substring(cut))) { typed.clear(); host.strip("The text changed, so I left it."); }
                else if (cut > 0) typed.push(last.substring(0, cut));
            }
            case READ_BACK -> {
                String all = screen.dictationText(node);
                say(all.isBlank() ? "It is empty." : all.length() > 600 ? all.substring(all.length() - 600) : all);
            }
            default -> { }
        }
        if (on && step.stop()) end(done());
    }

    private Box box(AgentAccessibilityService screen, AccessibilityNodeInfo node) {
        for (Box b : boxes) if (b.node.equals(node)) return b;
        Box b = new Box(node, screen.dictationText(node));
        boxes.add(b);
        typed.clear();
        return b;
    }

    private void type(AgentAccessibilityService screen, AccessibilityNodeInfo node, String text) {
        Box b = box(screen, node);
        String was = screen.dictationText(node), put = screen.dictate(node, text);
        if (put == null) { refuse(); return; }
        typed.push(put);
        words += text.trim().split("\\s+").length;
        b.after = screen.dictationText(node);
        // Some apps take the words a moment later, and a few say yes and take nothing.
        main.postDelayed(() -> {
            b.after = screen.dictationText(node);
            if (b.after.equals(was)) { typed.remove(put); if (on) refuse(); }
            else refused = 0;
        }, 500);
    }

    private void refuse() {
        if (++refused >= 2) end("I can't type in this box.");
        else host.strip("That did not go in. Say it once more.");
    }

    private boolean erase(AgentAccessibilityService screen, AccessibilityNodeInfo node, String tail) {
        Box b = box(screen, node);
        if (!screen.dictateErase(node, tail)) return false;
        b.after = screen.dictationText(node);
        main.postDelayed(() -> b.after = screen.dictationText(node), 500);
        return true;
    }

    private void say(String text) {
        HaleyVisibleVoice.Engine e = host.engine();
        if (e == null) return;
        e.hearing(false); // her own voice is never typed
        if (e.speak(text) == null) e.hearing(true);
    }

    /** The card's voice events while dictating; true when there is nothing more to do with this one. */
    boolean voice(String kind) {
        if (!on || kind.equals("transcript") || kind.equals("secondReading") || kind.equals("captureOpened")) return false;
        if (kind.equals("spoken") || kind.startsWith("speech")) main.postDelayed(() -> {
            HaleyVisibleVoice.Engine e = host.engine();
            if (on && e != null) { e.waitFor(60_000); e.hearing(true); }
        }, 300);
        return true;
    }

    private String done() { return words == 0 ? "Okay, I stopped dictating." : "Done. Say undo to take it all out again."; }

    void end(String say) {
        if (!on) return;
        on = false;
        main.removeCallbacks(begin);
        main.removeCallbacks(tick);
        try { context.unregisterReceiver(screenOff); } catch (IllegalArgumentException notOn) { }
        HaleyVisibleVoice.Engine e = host.engine();
        if (e != null) { e.hearing(false); e.unnamed(false); }
        if (words > 0) {
            List<Box> mine = new ArrayList<>(boxes);
            HaleyUndoLog.ONE.did("panel", null, null, told -> back(mine, told));
        }
        host.strip(null);
        host.over(say);
    }

    private static void back(List<Box> mine, Consumer<Map<String, Object>> told) {
        AgentAccessibilityService screen = AgentAccessibilityService.Companion.getInstance();
        int left = 0;
        for (Box b : mine) if (screen == null || !screen.dictateBack(b.node, b.after, b.before)) left++;
        told.accept(left == 0 ? HaleyUndoLog.told(HaleyUndoLog.DONE, "What you dictated is out again.")
                : HaleyUndoLog.told(HaleyUndoLog.GONE, "That text has changed since, or its page is closed, so I left it."));
    }
}
