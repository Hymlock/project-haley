package com.local.haley.agent.reader;

public final class HaleyReadAheadVoiceChangeTest {
    public static void main(String[] args) throws Exception {
        int[] voice = {1};
        ReadAhead queue = new ReadAhead(1, 1, 1f,
            (i, s) -> new ReadAhead.Speech(i, s, new short[]{(short) voice[0]}, 16000));
        queue.work();
        expect(queue.take(0, 0).pcm[0] == 1, "old frame buffered");
        voice[0] = 2;
        queue.invalidateVoice();
        expect(queue.take(0, 0) == null, "old voice must be dropped");
        queue.work();
        expect(queue.take(0, 0).pcm[0] == 2, "next chunk uses new voice");
        queue.close();

        ReadAhead[] crossed = new ReadAhead[1];
        int[] calls = {0};
        crossed[0] = new ReadAhead(1, 1, 1f, (i, s) -> {
            if (++calls[0] == 1) {
                crossed[0].invalidateVoice();
                return null;
            }
            return new ReadAhead.Speech(i, s, new short[]{2}, 16000);
        });
        crossed[0].work();
        expect(!crossed[0].failedAt(0), "stale failure cannot poison new voice");
        crossed[0].work();
        expect(crossed[0].take(0, 0).pcm[0] == 2, "retry using current choice succeeds");
        crossed[0].close();
    }

    private static void expect(boolean ok, String message) {
        if (!ok) throw new AssertionError(message);
    }
}
