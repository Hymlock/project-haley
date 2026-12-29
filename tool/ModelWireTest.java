import com.local.haley.agent.models.Capability;
import com.local.haley.agent.models.ErrorClass;
import com.local.haley.agent.models.Hop;
import com.local.haley.agent.models.HttpTransport;
import com.local.haley.agent.models.Json;
import com.local.haley.agent.models.OpenAiWire;
import com.local.haley.agent.models.Transport;
import com.sun.net.httpserver.HttpServer;

import java.io.OutputStream;
import java.net.InetSocketAddress;
import java.nio.charset.StandardCharsets;
import java.util.ArrayList;
import java.util.List;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicInteger;
import java.util.concurrent.atomic.AtomicReference;

/**
 * Host test for the online wire: reply shapes as the providers document them, and the transport
 * against a server on this PC only (127.0.0.1). No real provider is contacted and no key is used.
 */
public final class ModelWireTest {
    static int passed, failed;

    static void check(String name, boolean ok) {
        if (ok) passed++;
        else { failed++; System.out.println("FAIL " + name); }
    }

    public static void main(String[] a) throws Exception {
        json();
        stream();
        errors();
        transport();
        System.out.println(passed + " passed, " + failed + " failed");
        if (failed > 0) System.exit(1);
    }

    static void json() {
        Object v = Json.parse("{\"a\":[1,{\"b\":\"x\\n\\u00e9\\\"\"}],\"c\":null,\"d\":true}");
        check("nested value", "x\né\"".equals(Json.text(v, "a", 1, "b")));
        check("missing path is null", Json.text(v, "a", 5, "b") == null && Json.text(v, "zz") == null);
        check("malformed is null", Json.parse("{\"a\":") == null && Json.parse("") == null && Json.parse("{} x") == null);
        check("quote round trip", "a\"b\\c\nd\u0001".equals(Json.parse(Json.quote("a\"b\\c\nd\u0001"))));
        String body = OpenAiWire.chatBody("m-1", "be \"brief\"", "hi\nthere");
        Object b = Json.parse(body);
        check("body parses", b != null && "m-1".equals(Json.text(b, "model")) && Boolean.TRUE.equals(Json.at(b, "stream")));
        check("body messages", "be \"brief\"".equals(Json.text(b, "messages", 0, "content"))
                && "hi\nthere".equals(Json.text(b, "messages", 1, "content")));
        check("no system message when empty", "user".equals(Json.text(Json.parse(OpenAiWire.chatBody("m", "", "x")), "messages", 0, "role")));
    }

    static void stream() {
        OpenAiWire.Event e = OpenAiWire.line("data: {\"choices\":[{\"index\":0,\"delta\":{\"content\":\"Hel\"},\"finish_reason\":null}]}");
        check("text chunk", "Hel".equals(e.text) && !e.done && e.error == null);
        check("role-only chunk is nothing", quiet(OpenAiWire.line("data: {\"choices\":[{\"delta\":{\"role\":\"assistant\",\"content\":\"\"}}]}")));
        check("done line", OpenAiWire.line("data: [DONE]").done);
        check("comment and blank lines are nothing", quiet(OpenAiWire.line(": keep-alive")) && quiet(OpenAiWire.line("")) && quiet(OpenAiWire.line(null)));
        check("garbage data is nothing, not an error", quiet(OpenAiWire.line("data: <html>")));
        check("usage chunk with no choices is nothing", quiet(OpenAiWire.line("data: {\"choices\":[],\"usage\":{\"total_tokens\":9}}")));
        check("finish stop is nothing", quiet(OpenAiWire.line("data: {\"choices\":[{\"delta\":{},\"finish_reason\":\"stop\"}]}")));
        check("refusal field is a refusal",
                OpenAiWire.line("data: {\"choices\":[{\"delta\":{\"refusal\":\"I cannot help with that\"}}]}").error == ErrorClass.REFUSED);
        check("content_filter finish is a refusal",
                OpenAiWire.line("data: {\"choices\":[{\"delta\":{},\"finish_reason\":\"content_filter\"}]}").error == ErrorClass.REFUSED);
        check("error inside the stream",
                OpenAiWire.line("data: {\"error\":{\"message\":\"The server had an error\",\"type\":\"server_error\"}}").error == ErrorClass.SERVER);
    }

    static boolean quiet(OpenAiWire.Event e) { return e.text == null && !e.done && e.error == null; }

    static void errors() {
        check("401", OpenAiWire.errorBody(401, "{\"error\":{\"message\":\"Incorrect API key provided\",\"code\":\"invalid_api_key\"}}") == ErrorClass.AUTH);
        check("403 with any body", OpenAiWire.errorBody(403, "<html>forbidden</html>") == ErrorClass.AUTH);
        check("429", OpenAiWire.errorBody(429, "") == ErrorClass.RATE_LIMIT);
        check("429 quota", OpenAiWire.errorBody(429, "{\"error\":{\"code\":\"insufficient_quota\",\"message\":\"You exceeded your current quota\"}}") == ErrorClass.RATE_LIMIT);
        check("500, 502, 503", OpenAiWire.errorBody(500, "") == ErrorClass.SERVER && OpenAiWire.errorBody(502, "x") == ErrorClass.SERVER
                && OpenAiWire.errorBody(503, "{}") == ErrorClass.SERVER);
        check("504 and 408", OpenAiWire.errorBody(504, "") == ErrorClass.TIMEOUT && OpenAiWire.errorBody(408, "") == ErrorClass.TIMEOUT);
        check("a 500 that mentions unsupported is still the server",
                OpenAiWire.errorBody(500, "{\"error\":{\"message\":\"unsupported state\"}}") == ErrorClass.SERVER);
        check("a 401 that mentions unsupported is still the key",
                OpenAiWire.errorBody(401, "{\"error\":{\"message\":\"model not supported for this key\"}}") == ErrorClass.AUTH);
        check("context", OpenAiWire.errorBody(400, "{\"error\":{\"code\":\"context_length_exceeded\",\"message\":\"too long\"}}") == ErrorClass.CONTEXT_TOO_LONG);
        check("policy", OpenAiWire.errorBody(400, "{\"error\":{\"code\":\"content_policy_violation\",\"message\":\"rejected\"}}") == ErrorClass.REFUSED);
        check("unclear policy", OpenAiWire.errorBody(400, "{\"error\":{\"message\":\"blocked by organization policy\"}}") == ErrorClass.UNKNOWN_POLICY);
        check("unknown model", OpenAiWire.errorBody(404, "{\"error\":{\"code\":\"model_not_found\",\"message\":\"The model x does not exist\"}}") == ErrorClass.UNSUPPORTED);
        check("flat error string", OpenAiWire.errorBody(400, "{\"error\":\"This model does not support image input\"}") == ErrorClass.UNSUPPORTED);
        check("plain 400", OpenAiWire.errorBody(400, "{\"error\":{\"message\":\"bad field\"}}") == ErrorClass.BAD_OUTPUT);
        check("unreadable 400", OpenAiWire.errorBody(400, "<html>") == ErrorClass.BAD_OUTPUT);
    }

    // ---- the transport against a server on this PC ----

    static final class Got implements Transport.Sink {
        final StringBuilder text = new StringBuilder();
        final AtomicReference<ErrorClass> why = new AtomicReference<>();
        final CountDownLatch end = new CountDownLatch(1);
        volatile boolean done;
        final AtomicInteger afterEnd = new AtomicInteger();
        @Override public void text(String chunk) { if (end.getCount() == 0) afterEnd.incrementAndGet(); synchronized (text) { text.append(chunk); } }
        @Override public void done() { done = true; end.countDown(); }
        @Override public void failed(ErrorClass w) { why.set(w); end.countDown(); }
        boolean ended() throws InterruptedException { return end.await(5, TimeUnit.SECONDS); }
    }

    static void transport() throws Exception {
        AtomicInteger hits = new AtomicInteger();
        AtomicReference<String> seenAuth = new AtomicReference<>();
        AtomicReference<String> seenBody = new AtomicReference<>();
        CountDownLatch slowStarted = new CountDownLatch(1);
        CountDownLatch slowRelease = new CountDownLatch(1);
        HttpServer server = HttpServer.create(new InetSocketAddress("127.0.0.1", 0), 0);
        ExecutorService serverPool = Executors.newCachedThreadPool();
        server.setExecutor(serverPool);
        server.createContext("/", x -> {
            hits.incrementAndGet();
            String path = x.getRequestURI().getPath();
            seenAuth.set(x.getRequestHeaders().getFirst("Authorization"));
            String body = new String(x.getRequestBody().readAllBytes(), StandardCharsets.UTF_8);
            seenBody.set(body);
            String model = Json.text(Json.parse(body), "model");
            if (path.startsWith("/moved/")) {
                x.getResponseHeaders().add("Location", "http://127.0.0.1:" + server.getAddress().getPort() + "/v1/chat/completions");
                x.sendResponseHeaders(307, -1);
                x.close();
                return;
            }
            if ("bad-key".equals(model)) {
                byte[] b = "{\"error\":{\"message\":\"Incorrect API key provided\",\"code\":\"invalid_api_key\"}}".getBytes(StandardCharsets.UTF_8);
                x.sendResponseHeaders(401, b.length);
                try (OutputStream o = x.getResponseBody()) { o.write(b); }
                return;
            }
            x.getResponseHeaders().add("Content-Type", "text/event-stream");
            x.sendResponseHeaders(200, 0);
            OutputStream o = x.getResponseBody();
            try {
                o.write(": hello\n\n".getBytes(StandardCharsets.UTF_8));
                o.write("data: {\"choices\":[{\"delta\":{\"content\":\"Hel\"}}]}\n\n".getBytes(StandardCharsets.UTF_8));
                o.flush();
                if ("slow".equals(model)) {
                    slowStarted.countDown();
                    slowRelease.await(5, TimeUnit.SECONDS);
                }
                o.write("data: {\"choices\":[{\"delta\":{\"content\":\"lo\"}}]}\n\n".getBytes(StandardCharsets.UTF_8));
                if (!"cut".equals(model)) o.write("data: [DONE]\n\n".getBytes(StandardCharsets.UTF_8));
                o.close();
            } catch (Exception clientWentAway) {
                x.close();
            }
        });
        server.start();
        String base = "http://127.0.0.1:" + server.getAddress().getPort() + "/v1";
        ExecutorService io = Executors.newCachedThreadPool();
        ExecutorService post = Executors.newSingleThreadExecutor();
        boolean[] online = {true};
        List<String> gateAsked = new ArrayList<>();
        HttpTransport.Keys keys = new HttpTransport.Keys() {
            @Override public String baseUrl(String p) { return "none".equals(p) ? null : "moved".equals(p) ? base.replace("/v1", "/moved") : base; }
            @Override public String key(String p) { return "nokey".equals(p) ? null : "test-key-not-real"; }
        };
        HttpTransport t = new HttpTransport(h -> { synchronized (gateAsked) { gateAsked.add(h.id()); } return online[0]; }, keys, io, post, "Be brief.");
        try {
            Got ok = new Got();
            t.start(Hop.online("local", "m-1"), Capability.CHAT, "hi", ok);
            check("stream ends", ok.ended() && ok.done);
            check("stream text in order", "Hello".equals(ok.text.toString()));
            check("key sent as bearer", "Bearer test-key-not-real".equals(seenAuth.get()));
            check("request carries the words and the system line", seenBody.get().contains("\"hi\"") && seenBody.get().contains("Be brief."));
            check("gate asked for this hop", gateAsked.contains("local/m-1"));

            Got cut = new Got();
            t.start(Hop.online("local", "cut"), Capability.CHAT, "hi", cut);
            check("a stream cut off before its end is a network failure, not an answer", cut.ended() && !cut.done && cut.why.get() == ErrorClass.NETWORK);

            Got bad = new Got();
            t.start(Hop.online("local", "bad-key"), Capability.CHAT, "hi", bad);
            check("401 is the key", bad.ended() && bad.why.get() == ErrorClass.AUTH);

            int before = hits.get();
            Got noKey = new Got();
            t.start(Hop.online("nokey", "m-1"), Capability.CHAT, "hi", noKey);
            Got noBase = new Got();
            t.start(Hop.online("none", "m-1"), Capability.CHAT, "hi", noBase);
            check("no key or no address: nothing is sent", noKey.ended() && noKey.why.get() == ErrorClass.AUTH
                    && noBase.ended() && noBase.why.get() == ErrorClass.AUTH && hits.get() == before);

            online[0] = false;
            Got off = new Got();
            t.start(Hop.online("local", "m-1"), Capability.CHAT, "hi", off);
            check("gate closed: ends as cancelled", off.ended() && off.why.get() == ErrorClass.CANCELLED);
            check("gate closed: the server saw nothing", hits.get() == before);
            online[0] = true;

            before = hits.get();
            Got moved = new Got();
            t.start(Hop.online("moved", "m-1"), Capability.CHAT, "hi", moved);
            check("a redirect is not followed with the key", moved.ended() && !moved.done && hits.get() == before + 1);

            Got slow = new Got();
            Transport.Call call = t.start(Hop.online("local", "slow"), Capability.CHAT, "hi", slow);
            check("slow stream started", slowStarted.await(5, TimeUnit.SECONDS));
            Thread.sleep(150);
            call.cancel(true);
            slowRelease.countDown();
            Thread.sleep(400);
            post.submit(() -> { }).get(2, TimeUnit.SECONDS);
            check("after cancel nothing more is delivered", !slow.done && slow.why.get() == null && !slow.text.toString().contains("lo"));

            Got refused = new Got();
            HttpTransport dead = new HttpTransport(h -> true, new HttpTransport.Keys() {
                @Override public String baseUrl(String p) { return "http://127.0.0.1:1/v1"; }
                @Override public String key(String p) { return "test-key-not-real"; }
            }, io, post, "");
            dead.start(Hop.online("local", "m-1"), Capability.CHAT, "hi", refused);
            check("nothing listening is a network failure", refused.ended() && refused.why.get() == ErrorClass.NETWORK);
        } finally {
            server.stop(0);
            serverPool.shutdownNow();
            io.shutdownNow();
            post.shutdownNow();
        }
    }
}
