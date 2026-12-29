package com.local.haley.agent.ocr;

import java.io.IOException;
import java.nio.ByteBuffer;
import java.nio.ByteOrder;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.List;

/**
 * Host check of HaleyOcr's own post-processing on real PP-OCRv5 outputs (tool/ocr/ocr_host_check.py
 * runs the models and calls this). "boxes <dir> <name> <nw> <nh> <w> <h>" prints one box per line;
 * "read <dir> <name> <reader>" decodes each line's probabilities and prints the text.
 */
public final class HaleyOcrHostCheck {
  public static void main(String[] a) throws IOException {
    Path dir = Path.of(a[1]);
    if (a[0].equals("boxes")) {
      int nw = Integer.parseInt(a[3]), nh = Integer.parseInt(a[4]), w = Integer.parseInt(a[5]), h = Integer.parseInt(a[6]);
      float[] map = floats(dir.resolve(a[2] + ".det.f32"));
      List<HaleyOcr.Box> boxes = HaleyOcr.boxes(map, nw, nh, w / (float) nw, h / (float) nh, w, h);
      StringBuilder out = new StringBuilder();
      for (HaleyOcr.Box b : boxes) out.append(b.left()).append(' ').append(b.top()).append(' ').append(b.right()).append(' ').append(b.bottom()).append('\n');
      Files.writeString(dir.resolve(a[2] + ".boxes.txt"), out.toString());
      return;
    }
    String[] chars = HaleyOcr.charset(Files.readString(Path.of(a[3]), StandardCharsets.UTF_8));
    List<String> lines = Files.readAllLines(dir.resolve(a[2] + ".boxes.txt"));
    StringBuilder out = new StringBuilder();
    for (int i = 0; i < lines.size(); i++) {
      String[] v = lines.get(i).trim().split(" ");
      HaleyOcr.Box box = new HaleyOcr.Box(Float.parseFloat(v[0]), Float.parseFloat(v[1]), Float.parseFloat(v[2]), Float.parseFloat(v[3]));
      Path p = dir.resolve(a[2] + "." + a[4] + "." + i + ".f32");
      String[] shape = Files.readString(dir.resolve(a[2] + "." + a[4] + "." + i + ".shape")).trim().split(" ");
      float span = Float.parseFloat(shape[2]);
      HaleyOcr.Line l = HaleyOcr.decode(floats(p), Integer.parseInt(shape[0]), Integer.parseInt(shape[1]), chars,
          new HaleyOcr.Box((int) box.left(), (int) box.top(), (int) Math.ceil(box.right()), (int) Math.ceil(box.bottom())), span);
      out.append(l.text()).append('\t').append(String.format("%.2f", l.confidence())).append('\t').append(l.words().size()).append('\n');
    }
    Files.writeString(dir.resolve(a[2] + "." + a[4] + ".txt"), out.toString(), StandardCharsets.UTF_8);
  }

  private static float[] floats(Path p) throws IOException {
    ByteBuffer b = ByteBuffer.wrap(Files.readAllBytes(p)).order(ByteOrder.LITTLE_ENDIAN);
    float[] f = new float[b.remaining() / 4];
    b.asFloatBuffer().get(f);
    return f;
  }
}
