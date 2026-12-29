package com.local.haley.agent;

import java.util.Arrays;
import java.util.concurrent.ArrayBlockingQueue;
import java.util.function.Consumer;
import java.util.function.Supplier;

/**
 * What the wake word's microphone hears (16 kHz mono), lent to one listener on this phone: the
 * sound recognizer, only while the owner's switch for it is on. The wake loop never waits: when the
 * listener is slower, the newest piece is dropped. Every copy is wiped once it has been used.
 */
final class HaleySoundTap {
    private static volatile HaleySoundTap open;
    private static final class Piece {
        final float[] samples;
        final Consumer<float[]> deliver;
        Piece(float[] samples, Consumer<float[]> deliver) {
            this.samples = samples;
            this.deliver = deliver;
        }
    }
    private final ArrayBlockingQueue<Piece> waiting = new ArrayBlockingQueue<>(16);
    private final Supplier<Consumer<float[]>> atCapture;
    private final Thread worker;

    private HaleySoundTap(Supplier<Consumer<float[]>> to) {
        atCapture = to;
        worker = new Thread(() -> {
            try {
                while (open == this) {
                    Piece piece = waiting.take();
                    try {
                        if (open == this) piece.deliver.accept(piece.samples);
                    } finally {
                        Arrays.fill(piece.samples, 0f);
                    }
                }
            } catch (InterruptedException stopped) {
                // closed
            } catch (RuntimeException failed) {
                if (open == this) open = null;
            } finally {
                wipe();
            }
        }, "haley-sound-tap");
        worker.setDaemon(true);
    }

    /** Starts lending to [to], in place of whoever had it; null stops. The piece is wiped when [to] returns. */
    static void lend(Consumer<float[]> to) {
        lendStamped(to == null ? null : () -> to);
    }

    static synchronized void lendStamped(Supplier<Consumer<float[]>> to) {
        HaleySoundTap was = open, now = to == null ? null : new HaleySoundTap(to);
        open = now;
        if (was != null) was.worker.interrupt();
        if (now != null) now.worker.start();
    }

    /** From the wake loop, for each step. Does nothing at all while nobody listens. */
    static void heard(float[] chunk) {
        HaleySoundTap to = open;
        if (to == null) return;
        Consumer<float[]> deliver = to.atCapture.get();
        float[] copy = chunk.clone();
        if (!to.waiting.offer(new Piece(copy, deliver))) Arrays.fill(copy, 0f);
        else if (open != to) to.wipe();
    }

    private void wipe() {
        for (Piece left; (left = waiting.poll()) != null; ) Arrays.fill(left.samples, 0f);
    }
}
