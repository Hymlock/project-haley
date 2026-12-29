package com.local.haley.agent.models;

import java.io.BufferedReader;
import java.io.IOException;
import java.io.InputStream;
import java.io.InputStreamReader;
import java.io.OutputStream;
import java.net.HttpURLConnection;
import java.net.SocketTimeoutException;
import java.net.URL;
import java.nio.charset.StandardCharsets;
import java.util.concurrent.Executor;

/**
 * The one way out to an online model. Every call passes the {@link Gate} immediately before a
 * socket is opened, on the thread that opens it; with the gate closed nothing is connected.
 * The key comes from the {@link Keys} store at that moment and is never logged or kept here.
 * Results are posted back on the turn's scheduler through {@code post}.
 */
public final class HttpTransport implements Transport {
    public interface Gate {
        /** The owner's Online switch and every rule that goes with it, read now. */
        boolean open(Hop hop);
    }

    public interface Keys {
        /** The base address for this provider (https://api.example/v1), or null when it is not set up. */
        String baseUrl(String provider);
        /** The credential for this provider, or null. */
        String key(String provider);
    }

    private final Gate gate;
    private final Keys keys;
    private final Executor io;
    private final Executor post;
    private final String system;

    public HttpTransport(Gate gate, Keys keys, Executor io, Executor post, String system) {
        this.gate = gate;
        this.keys = keys;
        this.io = io;
        this.post = post;
        this.system = system;
    }

    @Override public Call start(Hop hop, Capability capability, String request, Sink sink) {
        final boolean[] stopped = {false};
        final HttpURLConnection[] open = {null};
        io.execute(() -> {
            ErrorClass failed = null;
            try {
                String base = keys.baseUrl(hop.provider);
                String key = keys.key(hop.provider);
                if (base == null || key == null) { failed = ErrorClass.AUTH; return; }
                if (!gate.open(hop)) { failed = ErrorClass.CANCELLED; return; } // no socket was opened
                HttpURLConnection c = (HttpURLConnection) new URL(base + "/chat/completions").openConnection();
                synchronized (stopped) {
                    if (stopped[0]) return;
                    open[0] = c;
                }
                c.setInstanceFollowRedirects(false); // the key never follows a redirect to another address
                c.setConnectTimeout(8000);
                c.setReadTimeout(30_000);
                c.setRequestMethod("POST");
                c.setDoOutput(true);
                c.setRequestProperty("Authorization", "Bearer " + key);
                c.setRequestProperty("Content-Type", "application/json");
                c.setRequestProperty("Accept", "text/event-stream");
                byte[] body = OpenAiWire.chatBody(hop.model, system, request).getBytes(StandardCharsets.UTF_8);
                try (OutputStream out = c.getOutputStream()) { out.write(body); }
                int status = c.getResponseCode();
                if (status != 200) {
                    failed = OpenAiWire.errorBody(status, read(c.getErrorStream()));
                    return;
                }
                boolean finished = false;
                try (BufferedReader r = new BufferedReader(new InputStreamReader(c.getInputStream(), StandardCharsets.UTF_8))) {
                    String line;
                    while ((line = r.readLine()) != null) {
                        if (isStopped(stopped)) return;
                        OpenAiWire.Event e = OpenAiWire.line(line);
                        if (e.error != null) { failed = e.error; return; }
                        if (e.text != null) { String t = e.text; post.execute(() -> { if (!isStopped(stopped)) sink.text(t); }); }
                        if (e.done) { finished = true; break; }
                    }
                }
                // A stream that just ends without its closing line was cut off.
                if (finished) post.execute(() -> { if (!isStopped(stopped)) sink.done(); });
                else failed = ErrorClass.NETWORK;
            } catch (SocketTimeoutException slow) {
                failed = ErrorClass.TIMEOUT;
            } catch (IOException | RuntimeException broken) {
                failed = ErrorClass.NETWORK;
            } finally {
                HttpURLConnection c = open[0];
                if (failed != null) {
                    if (c != null) c.disconnect();
                    ErrorClass why = failed;
                    post.execute(() -> { if (!isStopped(stopped)) sink.failed(why); });
                }
            }
        });
        return discard -> {
            HttpURLConnection c;
            synchronized (stopped) {
                stopped[0] = true;
                c = open[0];
            }
            // Closing the connection also stops a read in progress; it is never put back for reuse.
            if (c != null) io.execute(c::disconnect);
        };
    }

    private static boolean isStopped(boolean[] stopped) {
        synchronized (stopped) { return stopped[0]; }
    }

    private static String read(InputStream in) {
        if (in == null) return "";
        try (in) {
            return new String(in.readNBytes(64 * 1024), StandardCharsets.UTF_8);
        } catch (IOException unreadable) {
            return "";
        }
    }
}
