package com.local.haley.agent;

import android.view.SurfaceView;
import android.view.View;
import java.lang.reflect.Method;
import java.util.Map;

/**
 * The card's way to show the one open Office document (HaleyOfficeBridge, in builds with the
 * Office module). The card and Haley's screen share that single session: hosting a surface here
 * moves the live document into the card, releasing it hands it back. Without the Office module
 * every call does nothing and {@link #openDocument} answers null. Main thread only.
 */
public final class HaleyOfficeHost {
    private static final String BRIDGE = "com.privateagent.private_agent.HaleyOfficeBridge";
    private static Class<?> bridge;
    private static boolean looked;

    private HaleyOfficeHost() {}

    private static Class<?> bridge() {
        if (!looked) {
            looked = true;
            try { bridge = Class.forName(BRIDGE); } catch (ClassNotFoundException | LinkageError absent) { bridge = null; }
        }
        return bridge;
    }

    private static Object call(String name, Class<?>[] types, Object... args) {
        Class<?> b = bridge();
        if (b == null) return null;
        try {
            Method m = b.getMethod(name, types);
            return m.invoke(null, args);
        } catch (ReflectiveOperationException | LinkageError e) {
            return null;
        }
    }

    /** Whether this build can show Office documents at all. */
    public static boolean available() {
        return bridge() != null && android.os.Build.VERSION.SDK_INT >= android.os.Build.VERSION_CODES.S;
    }

    /**
     * Shows the document of {@code sessionId} (from {@link #openDocument}) in {@code view} once its
     * surface exists; a card of an earlier document never shows a later one. Nothing shows while
     * the phone is locked.
     */
    public static void host(SurfaceView view, long sessionId) {
        call("hostSurface", new Class<?>[]{SurfaceView.class, long.class}, view, sessionId);
    }

    /** {@code view} is hiding or going away; Haley's screen, if it waits, takes the document back. */
    public static void release(SurfaceView view) { call("releaseSurface", new Class<?>[]{SurfaceView.class}, view); }

    /** The card moved, expanded, contracted or docked. */
    public static void resize(SurfaceView view, int width, int height) {
        call("resizeSurface", new Class<?>[]{SurfaceView.class, int.class, int.class}, view, width, height);
    }

    /** sessionId, name, kind, modified, ready, page, pages of the open document; null when none is open. */
    @SuppressWarnings("unchecked")
    public static Map<String, Object> openDocument() {
        Object r = call("openDocument", new Class<?>[0]);
        return r instanceof Map ? (Map<String, Object>) r : null;
    }

    /**
     * The card's Edit: Haley pauses once her command in flight has finished. {@code done} gets
     * true on the main thread only then; false if the session is not current, locked or revoked.
     */
    public static void pauseAssistant(long sessionId, java.util.function.Consumer<Boolean> done) {
        if (!Boolean.TRUE.equals(call("pauseForCard", new Class<?>[]{long.class, java.util.function.Consumer.class}, sessionId, done))) done.accept(false);
    }

    /**
     * Closes the document of {@code sessionId} and drops its unsaved edits: only after the owner chose
     * "Discard the edits" and confirmed it. {@code done} gets true on the main thread once it closed.
     */
    public static void discard(long sessionId, java.util.function.Consumer<Boolean> done) {
        if (!Boolean.TRUE.equals(call("discardForCard", new Class<?>[]{long.class, java.util.function.Consumer.class}, sessionId, done))) done.accept(false);
    }

    /** Told true when Haley's full screen really shows the open page, false when it stops; null to stop listening. */
    public static void onScreen(java.util.function.Consumer<Boolean> listener) {
        call("onScreen", new Class<?>[]{java.util.function.Consumer.class}, listener);
    }

    /** The keyboard view for {@code surface} (add it 1x1 to the same window), or null without Office. */
    public static View typingFor(android.view.SurfaceView surface) {
        Object v = call("typingFor", new Class<?>[]{android.view.SurfaceView.class}, surface);
        return v instanceof View ? (View) v : null;
    }

    /** True while Haley's document screen (its Office view) is in a window, page shown or not. */
    public static boolean screenUp() {
        return Boolean.TRUE.equals(call("screenUp", new Class<?>[]{}));
    }

    /** True while Haley's document screen is up but a dialog or another page covers the document. */
    public static boolean screenHeld() {
        return Boolean.TRUE.equals(call("screenHeld", new Class<?>[]{}));
    }

    /** True while Haley's full screen really shows the open page. */
    public static boolean screenShows() {
        return Boolean.TRUE.equals(call("screenShows", new Class<?>[]{}));
    }

    /** Haley may edit again (voice or the card's menu); {@code done} as for {@link #pauseAssistant}. */
    public static void resumeAssistant(long sessionId, java.util.function.Consumer<Boolean> done) {
        if (!Boolean.TRUE.equals(call("resumeForCard", new Class<?>[]{long.class, java.util.function.Consumer.class}, sessionId, done))) done.accept(false);
    }

    /** True only while a card (not Haley's screen) really shows the page of {@code sessionId}. */
    public static boolean cardShows(long sessionId) {
        return Boolean.TRUE.equals(call("cardShows", new Class<?>[]{long.class}, sessionId));
    }

    /** True only while {@code view} really shows the page of {@code sessionId} (installed, unlocked, approved). */
    public static boolean isHostReady(SurfaceView view, long sessionId) {
        return Boolean.TRUE.equals(call("isHostReady", new Class<?>[]{SurfaceView.class, long.class}, view, sessionId));
    }

    /** The open session if it is exactly this approved file ({@code content://} address), else 0. */
    public static long sessionFor(String uri) {
        Object r = call("sessionFor", new Class<?>[]{String.class}, uri);
        return r instanceof Long l ? l : 0L;
    }

    /** Lets the headless engine (the card with the app closed) drive the same session. */
    static void registerHeadless(android.content.Context context, io.flutter.embedding.engine.FlutterEngine engine) {
        call("registerHeadless", new Class<?>[]{android.content.Context.class, io.flutter.embedding.engine.FlutterEngine.class},
                context, engine);
    }
}
