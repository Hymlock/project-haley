package com.local.haley.agent;

import java.io.DataInputStream;
import java.io.DataOutputStream;
import java.io.FileInputStream;
import java.io.FileOutputStream;

/** Packs and unpacks every clip of a file with HaleyWakeClipCodec, for tool/wake-learning/codec_check.py. Usage: <in.raw> <out.raw> */
public final class HaleyWakeClipCodecTool {
    public static void main(String[] args) throws Exception {
        long packed = 0, samples = 0;
        try (DataInputStream in = new DataInputStream(new java.io.BufferedInputStream(new FileInputStream(args[0])));
             DataOutputStream out = new DataOutputStream(new java.io.BufferedOutputStream(new FileOutputStream(args[1])))) {
            int n = in.readInt();
            out.writeInt(n);
            for (int i = 0; i < n; i++) {
                float[] x = new float[in.readInt()];
                for (int j = 0; j < x.length; j++) x[j] = in.readFloat();
                byte[] b = HaleyWakeClipCodec.pack(x, x.length);
                float[] y = HaleyWakeClipCodec.unpack(b);
                packed += b.length; samples += x.length;
                out.writeInt(y.length);
                for (float v : y) out.writeFloat(v);
            }
            System.out.println(n + " clips, " + packed / n + " bytes each on average for " + samples / n / 16000.0 + " s");
        }
    }
}
