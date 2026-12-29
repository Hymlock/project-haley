package com.local.haley.agent;

import com.sun.net.httpserver.HttpServer;
import java.net.InetAddress;
import java.net.InetSocketAddress;
import java.nio.charset.StandardCharsets;
import java.util.concurrent.atomic.AtomicInteger;

/** Sound goes out, and words are used, only while they still may be. Run on the PC against the compiled app classes. */
public final class HaleyOnlineEarsTest {
    private static int heard; // bytes of the last request the service got in full
    private static void check(boolean ok, String what) { if (!ok) throw new AssertionError(what); }

    public static void main(String[] a) throws Exception {
        AtomicInteger asked = new AtomicInteger();
        boolean[] allowed = {true}, turnsOffWhileAnswering = {false};
        HttpServer service = HttpServer.create(new InetSocketAddress(InetAddress.getLoopbackAddress(), 0), 0);
        service.createContext("/v1/stt", x -> {
            try {
                heard = x.getRequestBody().readAllBytes().length;
                if (turnsOffWhileAnswering[0]) allowed[0] = false;
                byte[] said = "{\"text\":\"full screen\"}".getBytes(StandardCharsets.UTF_8);
                x.sendResponseHeaders(200, said.length);
                x.getResponseBody().write(said);
            } finally { x.close(); }
        });
        service.start();
        String at = "http://127.0.0.1:" + service.getAddress().getPort() + "/v1/";
        try {
            check("{\"text\":\"full screen\"}".equals(HaleyOnlineEars.ask("xai", at, "test", new float[1600], () -> allowed[0])), "the answer");
            check(heard > 3200, "the sound was sent");
            turnsOffWhileAnswering[0] = true;
            check(HaleyOnlineEars.ask("xai", at, "test", new float[1600], () -> allowed[0]) == null, "words that came after it was turned off are not used");
            turnsOffWhileAnswering[0] = false;
            heard = 0;
            // Allowed at first, not any more once connected.
            check(HaleyOnlineEars.ask("xai", at, "test", new float[1600], () -> asked.incrementAndGet() == 1) == null, "turned off while connecting");
            Thread.sleep(300);
            check(heard == 0 && asked.get() == 2, "no sound was sent");
        } finally { service.stop(0); }
        System.out.println("HaleyOnlineEarsTest passed");
    }
}
