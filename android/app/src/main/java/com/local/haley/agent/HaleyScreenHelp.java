package com.local.haley.agent;

import android.accessibilityservice.AccessibilityService;
import android.app.KeyguardManager;
import android.content.Context;
import android.graphics.Rect;
import android.os.Build;
import android.os.SystemClock;
import android.view.accessibility.AccessibilityNodeInfo;
import com.privateagent.private_agent.AgentAccessibilityService;
import com.privateagent.private_agent.HaleyMediaChannel;
import java.util.*;
import java.util.function.Consumer;

/** Keep raw nodes, row names, field contents and the secure-window probe out of Dart. */
public final class HaleyScreenHelp {
    private static boolean locked(Context app) {
        var lock = app.getSystemService(KeyguardManager.class);
        return lock == null || lock.isDeviceLocked() || lock.isKeyguardLocked();
    }

    public static void read(Context app, boolean readText, Consumer<Map<String,Object>> reply) {
        if (locked(app)) { reply.accept(Map.of("status","locked")); return; }
        var service = AgentAccessibilityService.Companion.getInstance();
        long until = SystemClock.elapsedRealtime() + 2400;
        if (service == null) {
            if (readText) { reply.accept(Map.of("status","off")); return; }
            // The existing vision route checks for a safe capture provider itself.
            HaleyScreenVision.look(app, false, () -> SystemClock.elapsedRealtime() < until,
                text -> reply.accept(Map.of("status","off","vision",text)));
            return;
        }
        if (Build.VERSION.SDK_INT < 30) { reply.accept(Map.of("status","version")); return; }
        HaleyCardCover.aside(true, () -> {
            try {
                if (Build.VERSION.SDK_INT >= 33) service.clearCache();
                return HaleyScreenVision.frontTarget(app,service,true) != null;
            } catch (RuntimeException unavailable) { return true; }
        }, restore -> {
            var once = new java.util.concurrent.atomic.AtomicBoolean();
            Consumer<Map<String,Object>> done = data -> {
                if (once.compareAndSet(false, true)) { restore.run(); reply.accept(data); }
            };
            new android.os.Handler(app.getMainLooper()).postDelayed(
                () -> done.accept(Map.of("status","changed")), Math.max(1, until-SystemClock.elapsedRealtime()));
            try {
                var target = HaleyScreenVision.frontTarget(app, service, true);
                if (target == null) { done.accept(Map.of("status","changed")); return; }
                String pkg = target.id().app();
                if (HaleyScreenTap.androids(pkg)) { done.accept(Map.of("status","permission")); return; }
                // Asking one window whether it is private needs Android 14. Before that its controls are
                // read as the taps by name always read them, and a page with a password box is still refused.
                if (Build.VERSION.SDK_INT < 34) { looked(app, service, target, until, readText, done); return; }
                service.takeScreenshotOfWindow(target.id().id(), app.getMainExecutor(), new AccessibilityService.TakeScreenshotCallback() {
                    public void onFailure(int error) {
                        done.accept(Map.of("status",error == AccessibilityService.ERROR_TAKE_SCREENSHOT_SECURE_WINDOW ? "secure" : "changed"));
                    }
                    public void onSuccess(AccessibilityService.ScreenshotResult shot) {
                        shot.getHardwareBuffer().close();
                        if (once.get()) return;
                        looked(app, service, target, until, readText, done);
                    }
                });
            } catch (RuntimeException e) { done.accept(Map.of("status","changed")); }
        });
    }

    private static void looked(Context app, AgentAccessibilityService service, HaleyScreenVision.Target target, long until,
                               boolean readText, Consumer<Map<String,Object>> done) {
        java.util.concurrent.CompletableFuture.supplyAsync(() -> {
            var now = HaleyScreenVision.frontTarget(app, service, true);
            if (now == null || !target.id().equals(now.id()) || locked(app)) return null;
            return scan(app, now, until, readText);
        }).whenCompleteAsync((facts, error) -> {
            var last = HaleyScreenVision.frontTarget(app, service, true);
            if (facts == null || last == null || !last.id().equals(target.id()) || locked(app)
                    || service != AgentAccessibilityService.Companion.getInstance())
                done.accept(Map.of("status","changed"));
            else done.accept(facts);
        }, app.getMainExecutor());
    }

    private record Part(AccessibilityNodeInfo node, boolean row, AccessibilityNodeInfo press) {}

    private static Map<String,Object> scan(Context app, HaleyScreenVision.Target target, long until, boolean readText) {
        String pkg = target.id().app();
        boolean own = pkg.equals(app.getPackageName());
        Rect page = new Rect();
        target.root().getBoundsInScreen(page);
        var todo = new ArrayDeque<Part>();
        todo.add(new Part(target.root(), false, null));
        var words = new LinkedHashSet<String>();
        var controls = new ArrayList<Map<String,Object>>();
        var flags = new HashSet<String>();
        var names = new HashMap<String,Integer>();
        int count = 0, photos = 0, items = 0;
        while (!todo.isEmpty()) {
            if (++count > 800 || SystemClock.elapsedRealtime() >= until) return Map.of("status","changed");
            var part = todo.removeFirst();
            var node = part.node();
            if (!node.isVisibleToUser()) continue;
            if (node.isPassword()) return Map.of("status","secure");
            if (node.getText() != null && !node.isEditable() && !node.getText().toString().isBlank()) flags.add("readable");
            String type = String.valueOf(node.getClassName());
            boolean row = part.row() || node.getCollectionItemInfo() != null;
            boolean list = row || node.getCollectionInfo() != null || type.endsWith("ListView")
                    || type.endsWith("RecyclerView") || type.endsWith("GridView");
            var press = node.isClickable() || node.isEditable() ? node : part.press();
            for (int i=0; i<node.getChildCount(); i++) {
                var child = node.getChild(i);
                if (child != null) todo.add(new Part(child,list,press));
            }
            if (!node.isEnabled() && !readText) continue;
            if (readText) {
                if (!node.isEditable()) {
                    CharSequence text = node.getText();
                    if (text == null) text = node.getContentDescription();
                    if (text != null && !text.toString().isBlank()) words.add(text.toString().trim());
                }
                continue;
            }
            var actions = node.getActionList();
            if (node.isScrollable() && !type.endsWith("HorizontalScrollView") && !type.contains("ViewPager")) {
                if (actions.contains(AccessibilityNodeInfo.AccessibilityAction.ACTION_SCROLL_DOWN)
                        || actions.contains(AccessibilityNodeInfo.AccessibilityAction.ACTION_SCROLL_FORWARD)) flags.add("down");
                if (actions.contains(AccessibilityNodeInfo.AccessibilityAction.ACTION_SCROLL_UP)
                        || actions.contains(AccessibilityNodeInfo.AccessibilityAction.ACTION_SCROLL_BACKWARD)) flags.add("up");
            }
            if (press == null || !press.isEnabled()) continue;
            if (own) {
                // Named taps deliberately exclude Haley. Only her settings
                // registry may resolve a visible toggle into a voice command.
                if (!row && press.isCheckable() && !node.isEditable()) {
                    String title = node.getContentDescription() == null ? HaleyScreenTap.own(node)
                        : node.getContentDescription().toString().split("\\n",2)[0].trim();
                    if (!title.isBlank() && title.length() <= 50)
                        controls.add(Map.of("name",title,"role",press.isChecked() ? "on" : "off"));
                }
                continue;
            }
            if (row) {
                if (node.equals(press) && !node.isEditable()) {
                    if (HaleyScreenTap.is(node,"photo",page)) photos++;
                    else if (HaleyScreenTap.is(node,"item",page) && !HaleyScreenTap.words(node).isEmpty()) items++;
                }
                continue;
            }
            if (press.isEditable() && !node.equals(press)) continue;
            if (press.isEditable() && press.isFocused() && actions.contains(AccessibilityNodeInfo.AccessibilityAction.ACTION_SET_TEXT)) flags.add("typing");
            if (press.isEditable() && (node.getHintText() == null || node.getHintText().length()==0)) continue;
            if (press.isEditable() && node.getContentDescription()!=null && node.getContentDescription().length()>0
                    && !node.getHintText().toString().contentEquals(node.getContentDescription())) continue;
            String name = HaleyScreenTap.own(node);
            if (name.chars().anyMatch(c -> Character.isISOControl(c) || Character.getType(c)==Character.FORMAT)
                    || name.contains("@") || name.contains("://")) continue;
            if (name.isEmpty() || name.length()>36 || name.split(" ").length>5) continue;
            var ask = HaleyScreenTapWords.parse("tap " + name);
            if (ask == null || ask.name().isEmpty() || HaleyScreenTapWords.fits(name, ask)<3 || HaleyScreenTapWords.spends(name)) continue;
            names.merge(ask.name(),1,Integer::sum);
            String hint = String.valueOf(press.getExtras().get("AccessibilityNodeInfo.roleDescription"));
            String role = press.isCheckable() ? (press.isChecked() ? "on" : "off")
                : press.isEditable() ? "field"
                : hint.equalsIgnoreCase("tab") || type.endsWith("TabWidget") ? "tab"
                : hint.equalsIgnoreCase("menu") || type.endsWith("MenuItem") ? "menu" : "button";
            controls.add(Map.of("name",name,"key",ask.name(),"role",role));
        }
        if (readText) return Map.of("status","ok","window",target.id().id() + ":" + pkg,"text",String.join("\n",words));
        if (photos > 0) flags.add("photo");
        if (photos > 1) flags.add("photos");
        if (items > 0) flags.add("item");
        if (items > 1) flags.add("items");
        if (!own) controls.removeIf(c -> names.get(c.get("key")) != 1);
        if (!own) {
            flags.addAll(HaleyMediaChannel.screenControls(app,pkg));
            if (pkg.equals(android.provider.Telephony.Sms.getDefaultSmsPackage(app)))
                flags.add(app.checkSelfPermission(android.Manifest.permission.READ_SMS)==0 ? "sms" : "smsDenied");
        }
        return Map.of("status","ok","controls",controls,"flags",new ArrayList<>(flags),"own",own);
    }
}

