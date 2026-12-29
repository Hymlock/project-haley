// Host check of HaleyApm.Framer: reads of any size reach APM as whole 10 ms frames, every sample
// once and in order; the microphone comes back one frame late, never with a gap or a repeat.
// javac -d %TEMP%/apmt android/app/src/main/java/com/local/haley/agent/HaleyApm.java tool/HaleyApmFramerTest.java
// (HaleyApm needs android.content.Context: compile against android.jar, run with it on the classpath.)
package com.local.haley.agent;

public final class HaleyApmFramerTest {
    static int fails = 0;
    static void check(boolean ok, String what) { if (!ok) { fails++; System.out.println("FAIL " + what); } }

    public static void main(String[] a) {
        int[][] readPlans = {{512}, {100, 333, 7, 512, 1}, {160}, {480, 2000}, {1}};
        for (int frame : new int[]{160, 240, 480}) {
            for (int[] plan : readPlans) {
                // Microphone: values 1..N; processed frames are negated so "was processed" shows.
                HaleyApm.Framer mic = new HaleyApm.Framer();
                int next = 1, total = 0;
                java.util.ArrayList<Integer> got = new java.util.ArrayList<>();
                java.util.ArrayList<Integer> seenByApm = new java.util.ArrayList<>();
                for (int r = 0; r < 60; r++) {
                    int n = plan[r % plan.length];
                    short[] pcm = new short[n + 3];
                    for (int i = 0; i < n; i++) pcm[3 + i] = (short) (next++ % 30000);
                    total += n;
                    mic.feed(pcm, 3, n, frame, true, (arr, at) -> {
                        for (int i = 0; i < frame; i++) { seenByApm.add((int) arr[at + i]); arr[at + i] = (short) -arr[at + i]; }
                    });
                    for (int i = 0; i < n; i++) got.add((int) pcm[3 + i]);
                }
                check(got.size() == total, "count " + frame);
                for (int i = 0; i < frame && i < got.size(); i++) check(got.get(i) == 0, "lead silence " + frame);
                for (int i = frame; i < got.size(); i++) {
                    int want = -((i - frame + 1) % 30000);
                    if (got.get(i) != want) { check(false, "order frame=" + frame + " plan=" + java.util.Arrays.toString(plan) + " at " + i + " got " + got.get(i) + " want " + want); break; }
                }
                check(seenByApm.size() % frame == 0 && seenByApm.size() >= total - frame + 1, "apm saw whole frames " + frame);
            }
            // Speaker: frames only, nothing given back, every sample once.
            HaleyApm.Framer speaker = new HaleyApm.Framer();
            java.util.ArrayList<Integer> fed = new java.util.ArrayList<>();
            int next = 1;
            for (int n : new int[]{960, 13, 7000, 1, 239, 480}) {
                short[] pcm = new short[n];
                for (int i = 0; i < n; i++) pcm[i] = (short) next++;
                short[] copy = pcm.clone();
                speaker.feed(pcm, 0, n, frame, false, (arr, at) -> { for (int i = 0; i < frame; i++) fed.add((int) arr[at + i]); });
                check(java.util.Arrays.equals(pcm, copy), "speaker pcm untouched");
            }
            for (int i = 0; i < fed.size(); i++) if (fed.get(i) != i + 1) { check(false, "speaker order " + frame); break; }
            check(fed.size() == (next - 1) / frame * frame, "speaker whole frames " + frame);
        }
        System.out.println(fails == 0 ? "HaleyApmFramerTest: all passed" : "HaleyApmFramerTest: " + fails + " failed");
        System.exit(fails == 0 ? 0 : 1);
    }
}
