package com.local.haley.agent;

/** Two low-pass crossovers split a short mono window. Only three levels ever leave this method. */
final class HaleyBands {
    static String measure(short[] pcm, int start, int count, int rate) {
        double a = 1 - Math.exp(-2 * Math.PI * 350 / rate);
        double b = 1 - Math.exp(-2 * Math.PI * 2400 / rate);
        double bass = 0, body = 0, l = 0, m = 0, h = 0;
        int n = Math.min(count, rate / 32);
        if (n <= 0) return "0,0,0";
        for (int i = start; i < start + n; i++) {
            double x = pcm[i] / 32768.0;
            bass += a * (x - bass);
            body += b * (x - body);
            l += bass * bass;
            m += (body - bass) * (body - bass);
            h += (x - body) * (x - body);
        }
        return level(l/n) + "," + level(m/n) + "," + level(h/n);
    }

    private static int level(double power) {
        return (int)Math.min(100, 22 * Math.log1p(100 * Math.sqrt(power)));
    }
}
