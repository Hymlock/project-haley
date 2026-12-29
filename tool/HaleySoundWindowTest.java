package com.local.haley.agent;
import java.util.*;

class HaleySoundWindowTest {
    public static void main(String[] args) {
        HaleySoundWindow w = new HaleySoundWindow();
        List<String> found = new ArrayList<>();
        int[] calls = {0};
        HaleySoundWindow.Model fake = new HaleySoundWindow.Model() {
            public Set<String> classify(float[] pcm) {
                calls[0]++;
                return Set.of(HaleySoundWindow.category("Doorbell"));
            }
            public void close() {}
        };
        float[] chunk = new float[1600];
        for (int i=0;i<60;i++) w.feed(chunk, i*100L, fake, found::add);
        if (calls[0]!=0) throw new AssertionError("silence");
        w.clear();
        Arrays.fill(chunk, .05f);
        for (int i=0;i<59;i++) w.feed(chunk, 6000+i*100L, fake, found::add);
        if (!found.isEmpty()) throw new AssertionError("single hit");
        for (int i=59;i<120;i++) w.feed(chunk, 6000+i*100L, fake, found::add);
        if (!found.equals(List.of("sound_doorbell"))) throw new AssertionError(found);
        for (int i=0;i<40;i++) w.feed(chunk, 90000+i*100L, fake, found::add);
        if (found.size()!=1) throw new AssertionError("old audio reused");
        for (int i=40;i<60;i++) w.feed(chunk, 90000+i*100L, fake, found::add);
        if (found.size()!=2 || HaleySoundWindow.category("Speech")!=null) throw new AssertionError();
        // A reset after 5 seconds leaves a partial window and one old hit.
        // Only the unrelated dog stream may fire at 6 seconds. Doorbell
        // needs two complete post-boundary windows and no false cooldown.
        HaleySoundWindow.Model both = new HaleySoundWindow.Model() {
            public Set<String> classify(float[] pcm) { return Set.of("doorbell", "dog"); }
            public void close() {}
        };
        w.replaced();
        found.clear();
        for (int i=0;i<120;i++) {
            long gate = i < 50 ? 1 : 2;
            w.feed(chunk, i*100L, gate, both, (k,t) -> k.equals("sound_dog") || t >= gate,
                (k,t) -> { found.add(k + t); return true; });
            if (i==99 && !found.equals(List.of("sound_dog1"))) throw new AssertionError(found);
        }
        if (!found.equals(List.of("sound_dog1","sound_doorbell2"))) throw new AssertionError(found);
        for (int i=120;i<180;i++) {
            w.feed(chunk, i*100L, 3, both, (k,t) -> k.equals("sound_dog") || t >= 3,
                (k,t) -> { found.add(k + t); return true; });
        }
        if (!found.equals(List.of("sound_dog1","sound_doorbell2","sound_doorbell3"))) throw new AssertionError(found);
        System.out.println("Window checks passed");
    }
}
