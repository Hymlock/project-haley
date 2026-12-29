package com.local.haley.agent;

import java.io.File;
import java.io.FileInputStream;
import java.io.InputStream;
import java.util.ArrayList;
import java.util.List;

/**
 * How HaleyWakeTrainer.L2_SCORED was chosen, without the sealed clip set. Trains the "Haley"
 * layer at each strength on four fifths of the bundled training rows plus the owner's first
 * examples (the test fixture's first 60 wakes and 6 denied ones), and scores it on rows it never
 * saw and that are not sealed: the other fifth of the bundled rows and the rest of the fixture
 * (all from training voices). The rule, fixed before looking: the strength whose layer catches
 * the most real wakes there while rejecting no fewer false ones than the model alone; on a tie,
 * the stronger hold. The sealed set is printed last, for the chosen strength only.
 *
 * Usage: java ... HaleyWakeL2Pick <wake-learning.bin> <tool/wake-learning>
 */
public final class HaleyWakeL2Pick {
    static final float LINE = 0.5f;

    static HaleyWakeBundle read(File f) throws Exception {
        try (InputStream in = new FileInputStream(f)) { return HaleyWakeBundle.read(in); }
    }

    static HaleyWakeHead train(HaleyWakeStarter.Split split, int dims, int version, double l2, int kind) {
        HaleyWakeTrainer.Data d = new HaleyWakeTrainer.Data(split, dims);
        d.l2 = l2; d.free = dims - 1;
        HaleyWakeTrainer.State s = new HaleyWakeTrainer.State(dims);
        for (int i = 0; i < HaleyWakeTrainer.ITERATIONS; i++) HaleyWakeTrainer.step(d, s);
        return HaleyWakeTrainer.head(d, s, dims, version, kind, LINE);
    }

    public static void main(String[] args) throws Exception {
        HaleyWakeBundle bundle = read(new File(args[0])), use = read(new File(args[1], "haley-use-fixture.bin"));
        int dims = bundle.dims + 1;
        HaleyWakeStarter.Split part = new HaleyWakeStarter.Split(), all = new HaleyWakeStarter.Split();
        List<int[]> check = new ArrayList<>(); // {0 bundle or 1 fixture, row}
        for (int i = 0; i < bundle.count(); i++) {
            int k = bundle.kind[i];
            if (k != HaleyWakeBundle.HALEY && k != HaleyWakeBundle.NEGATIVE) continue;
            float[] row = HaleyWakeLayer.with(bundle.x[i], bundle.base[i]);
            (k == HaleyWakeBundle.HALEY ? all.trainKokoro : all.trainNegative).add(row);
            if (Math.floorMod(bundle.source[i], 5) == 0) check.add(new int[] {0, i});
            else (k == HaleyWakeBundle.HALEY ? part.trainKokoro : part.trainNegative).add(row);
        }
        int wakes = 0, denied = 0;
        for (int i = 0; i < use.count(); i++) {
            boolean woke = use.base[i] > LINE, real = use.kind[i] == 1;
            boolean taken = woke && (real ? wakes < 60 : denied < 6);
            if (!taken) { check.add(new int[] {1, i}); continue; }
            if (real) wakes++; else denied++;
            float[] row = HaleyWakeLayer.with(use.x[i], use.base[i]);
            for (HaleyWakeStarter.Split s : new HaleyWakeStarter.Split[] {part, all}) (real ? s.trainOwner : s.trainNegative).add(row);
        }
        int positives = 0, negatives = 0, baseCaught = 0, baseRejected = 0;
        for (int[] c : check) {
            HaleyWakeBundle b = c[0] == 0 ? bundle : use;
            boolean real = b.kind[c[1]] == 1, wakesNow = b.base[c[1]] > LINE;
            if (real) { positives++; if (wakesNow) baseCaught++; } else { negatives++; if (!wakesNow) baseRejected++; }
        }
        System.out.println("rows never trained on and not sealed: " + positives + " real, " + negatives + " not; the model alone: caught " + baseCaught + ", rejected " + baseRejected);
        double[] grid = {0.01, 0.03, 0.1, 0.3, 1.0, 3.0};
        double best = grid[grid.length - 1];
        int bestCaught = -1;
        for (double l2 : grid) {
            StringBuilder line = new StringBuilder("hold " + l2 + ":");
            int rescueCaught = 0, rescueRejected = 0;
            for (int kind : new int[] {HaleyWakeLayer.RESCUE, HaleyWakeLayer.SUPPRESS}) {
                HaleyWakeLayer layer = new HaleyWakeLayer(kind, HaleyWakeLayer.floor(kind, LINE), train(part, dims, bundle.version, l2, kind));
                int caught = 0, rejected = 0;
                for (int[] c : check) {
                    HaleyWakeBundle b = c[0] == 0 ? bundle : use;
                    boolean w = layer.wakes(b.base[c[1]], b.x[c[1]]);
                    if (b.kind[c[1]] == 1) { if (w) caught++; } else if (!w) rejected++;
                }
                line.append(kind == HaleyWakeLayer.RESCUE ? "  taking wakes under the line: " : "  holding wakes back: ").append("caught ").append(caught).append(", rejected ").append(rejected);
                if (kind == HaleyWakeLayer.RESCUE) { rescueCaught = caught; rescueRejected = rejected; }
            }
            System.out.println(line);
            if (rescueRejected >= baseRejected && rescueCaught >= bestCaught) { best = l2; bestCaught = rescueCaught; }
        }
        System.out.println("chosen: " + best + (bestCaught < 0 ? " (none rejected as many as the model alone: the strongest hold)" : "") + "; in the trainer: " + HaleyWakeTrainer.L2_SCORED);
        // The sealed set, for the chosen strength only, trained as the phone trains (all bundled rows).
        for (int kind : new int[] {HaleyWakeLayer.RESCUE, HaleyWakeLayer.SUPPRESS}) {
            HaleyWakeLayer layer = new HaleyWakeLayer(kind, HaleyWakeLayer.floor(kind, LINE), train(all, dims, bundle.version, best, kind));
            int caught = 0, rejected = 0, bc = 0, br = 0, p = 0, n = 0;
            for (int i = 0; i < bundle.count(); i++) {
                if (bundle.kind[i] < HaleyWakeBundle.SEALED_HALEY) continue;
                boolean real = bundle.kind[i] == HaleyWakeBundle.SEALED_HALEY, w = layer.wakes(bundle.base[i], bundle.x[i]), b = bundle.base[i] > LINE;
                if (real) { p++; if (w) caught++; if (b) bc++; } else { n++; if (!w) rejected++; if (!b) br++; }
            }
            System.out.println("sealed set at " + best + (kind == HaleyWakeLayer.RESCUE ? ", taking wakes under the line: " : ", holding wakes back: ") + "caught " + bc + " -> " + caught + " of " + p + ", rejected " + br + " -> " + rejected + " of " + n);
        }
    }
}
