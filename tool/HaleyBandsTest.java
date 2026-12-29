package com.local.haley.agent;

public class HaleyBandsTest {
    public static void main(String[] args) {
        for (int rate : new int[]{16000, 24000, 48000}) {
            short[] pcm = new short[rate / 30];
            if (!HaleyBands.measure(pcm, 0, pcm.length, rate).equals("0,0,0")) throw new AssertionError();
            for (int band = 0; band < 3; band++) {
                double hz = new int[]{120, 1100, 6700}[band];
                for (int i=0; i<pcm.length; i++) pcm[i]=(short)(4000*Math.sin(i*2*Math.PI*hz/rate));
                String[] levels = HaleyBands.measure(pcm, 0, pcm.length, rate).split(",");
                for (int i=0; i<3; i++) if (i!=band && Integer.parseInt(levels[i]) >= Integer.parseInt(levels[band]))
                    throw new AssertionError(rate + " " + hz + " " + java.util.Arrays.toString(levels));
            }
        }
        System.out.println("Silence and three bands passed at three sample rates");
    }
}
