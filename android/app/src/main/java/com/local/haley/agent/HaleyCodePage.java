package com.local.haley.agent;

import android.content.Context;
import android.graphics.Color;
import android.webkit.WebResourceRequest;
import android.webkit.WebResourceResponse;
import android.webkit.WebSettings;
import android.webkit.WebView;
import android.webkit.WebViewClient;
import android.widget.FrameLayout;
import android.widget.TextView;

import java.io.ByteArrayInputStream;
import java.io.File;
import java.io.FileInputStream;
import java.io.IOException;
import java.util.Locale;

/**
 * A coding project's finished page on its Home card (owner, Dec 7: the card shows the page by
 * itself). The page and its own files are served from the project folder on this phone under
 * one made-up address; anything else it asks for (the internet, other files) gets nothing.
 */
final class HaleyCodePage extends FrameLayout {
    static final String DOMAIN = "haley-page.local";
    private final String id;
    private final String location;
    /** Each project gets its own origin, so one page never shares storage with another. */
    private final String host;
    private final TextView note;
    private WebView web;
    private boolean failed;
    private File root;

    HaleyCodePage(Context context, String id, String location) {
        super(context);
        this.id = id;
        this.location = location;
        this.host = hostFor((location == null ? "" : location + ":") + id);
        note = new TextView(context);
        note.setTextColor(HaleyPalette.GLASS.ink);
        note.setTextSize(HaleyTone.LABEL);
        note.setBackgroundColor(HaleyPalette.GLASS.surface); // also read over a page that failed half-drawn, which is white
        int pad = HaleyTone.dp(context, 8);
        note.setPadding(pad, pad, pad, pad);
        note.setAccessibilityLiveRegion(ACCESSIBILITY_LIVE_REGION_POLITE);
        note.setText("Loading the page…");
        addView(note);
    }

    /** The project's folder, where Haley's coding workspace keeps it, or null. */
    static File folder(Context c, String id, String location) {
        return HaleyProjectFiles.project(new File("/storage/emulated/0/Documents/Haley/Code"),
                new File(c.getApplicationInfo().dataDir, "app_flutter/Code"), id, location);
    }

    void reload() {
        close();
        load();
    }

    private boolean unlocked() {
        var lock = getContext().getSystemService(android.app.KeyguardManager.class);
        return lock != null && !lock.isDeviceLocked() && !lock.isKeyguardLocked();
    }

    static String hostFor(String id) {
        try {
            byte[] d = java.security.MessageDigest.getInstance("SHA-256").digest(String.valueOf(id).getBytes(java.nio.charset.StandardCharsets.UTF_8));
            StringBuilder h = new StringBuilder("p");
            for (int i = 0; i < 8; i++) h.append(String.format(Locale.ROOT, "%02x", d[i]));
            return h + "." + DOMAIN;
        } catch (java.security.NoSuchAlgorithmException e) {
            return "p." + DOMAIN;
        }
    }

    void say(String text) {
        note.setText(text);
        note.setVisibility(VISIBLE);
    }

    void load() {
        if (web != null) return;
        if (!unlocked()) { say("Unlock the phone to see the page."); return; }
        root = folder(getContext(), id, location);
        if (root == null) { say("I couldn't identify one preview page for this exact project."); return; }
        say("Loading the page…");
        web = new WebView(getContext());
        web.setBackgroundColor(Color.WHITE);
        WebSettings s = web.getSettings();
        s.setJavaScriptEnabled(true); // the owner's own page, which may be a script
        s.setAllowFileAccess(false);
        s.setAllowContentAccess(false);
        s.setDomStorageEnabled(false);
        s.setGeolocationEnabled(false);
        s.setSupportMultipleWindows(false);
        s.setMixedContentMode(WebSettings.MIXED_CONTENT_NEVER_ALLOW);
        s.setCacheMode(WebSettings.LOAD_NO_CACHE);
        s.setDatabaseEnabled(false);
        s.setSaveFormData(false);
        // No network at all: every request is answered from the project folder or refused.
        s.setBlockNetworkLoads(true);
        android.webkit.CookieManager.getInstance().setAcceptThirdPartyCookies(web, false);
        web.setWebViewClient(new WebViewClient() {
            @Override public WebResourceResponse shouldInterceptRequest(WebView view, WebResourceRequest request) {
                return "GET".equals(request.getMethod()) ? serve(request.getUrl()) : blocked();
            }
            @Override public boolean shouldOverrideUrlLoading(WebView view, WebResourceRequest request) {
                // Links inside the page stay inside the project; nothing opens elsewhere.
                return !"https".equals(request.getUrl().getScheme()) || !host.equals(request.getUrl().getHost());
            }
            @Override public void onPageFinished(WebView view, String url) { if (!failed) note.setVisibility(GONE); }
            @Override public void onReceivedError(WebView view, WebResourceRequest request, android.webkit.WebResourceError error) {
                if (request.isForMainFrame()) { failed = true; say("The page could not be shown (" + error.getDescription() + ")."); }
            }
            @Override public void onReceivedHttpError(WebView view, WebResourceRequest request, WebResourceResponse response) {
                if (request.isForMainFrame()) { failed = true; say("The page could not be shown: its main file is missing or not allowed."); }
            }
            @Override public boolean onRenderProcessGone(WebView view, android.webkit.RenderProcessGoneDetail detail) {
                // The page's renderer stopped: drop this view and say so; the panel carries on.
                close();
                say("The page stopped working. Hold the card and choose Live page to try again.");
                return true;
            }
        });
        addView(web, 0, new LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.MATCH_PARENT));
        failed = false;
        web.loadUrl("https://" + host + "/index.html");
    }

    private WebResourceResponse serve(android.net.Uri url) {
        if (!"https".equals(url.getScheme()) || !host.equals(url.getHost()) || url.getPort() != -1 || !unlocked())
            return blocked();
        File f = HaleyProjectFiles.asset(root, url.getPath());
        if (f == null) return blocked();
        try {
            return new WebResourceResponse(mime(f.getName()), "utf-8", 200, "OK", java.util.Map.of(
                "Cache-Control", "no-store",
                "X-Content-Type-Options", "nosniff",
                "Content-Security-Policy", "default-src 'none'; script-src 'self' 'unsafe-inline'; "
                    + "style-src 'self' 'unsafe-inline'; img-src 'self' data:; font-src 'self' data:; media-src 'self' blob:; "
                    + "connect-src 'none'; frame-src 'none'; object-src 'none'; base-uri 'none'; form-action 'none'"),
                new FileInputStream(f));
        } catch (IOException e) {
            return blocked();
        }
    }

    private static WebResourceResponse blocked() {
        return new WebResourceResponse("text/plain", "utf-8", 403, "Not on this phone", null, new ByteArrayInputStream(new byte[0]));
    }

    static String mime(String name) {
        String n = name.toLowerCase(Locale.ROOT);
        if (n.endsWith(".html") || n.endsWith(".htm")) return "text/html";
        if (n.endsWith(".css")) return "text/css";
        if (n.endsWith(".js") || n.endsWith(".mjs")) return "text/javascript";
        if (n.endsWith(".json")) return "application/json";
        if (n.endsWith(".svg")) return "image/svg+xml";
        if (n.endsWith(".png")) return "image/png";
        if (n.endsWith(".jpg") || n.endsWith(".jpeg")) return "image/jpeg";
        if (n.endsWith(".gif")) return "image/gif";
        if (n.endsWith(".webp")) return "image/webp";
        if (n.endsWith(".wav")) return "audio/wav";
        if (n.endsWith(".mp3")) return "audio/mpeg";
        return "application/octet-stream";
    }

    @Override protected void onDetachedFromWindow() {
        close();
        super.onDetachedFromWindow();
    }

    void close() {
        if (web != null) {
            web.stopLoading();
            removeView(web);
            web.destroy();
            web = null;
        }
    }
}
