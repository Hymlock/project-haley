package com.local.haley.agent.ocr;

import java.util.List;

/** Which of the five readings of a picture to believe: Latin, Chinese, Japanese, Korean, Hindi. */
public final class HaleySignPick {
  private HaleySignPick() {}

  public static final int LATIN = 0, CHINESE = 1, JAPANESE = 2, KOREAN = 3, HINDI = 4;

  public record Line(String text, float confidence) {}

  /** A whole page of plainly Latin words: the other readers need not look. */
  public static boolean page(List<Line> latin) {
    int letters = 0, sure = 0;
    for (Line l : latin) {
      int n = (int) l.text().codePoints().filter(Character::isLetter).count();
      letters += n;
      if (l.confidence() >= 0.8f) sure += n;
    }
    return letters >= 250 && sure >= letters * 0.9;
  }

  /** The reader of [readings] (in the order above) whose own letters are really there. */
  public static int best(List<List<Line>> readings) {
    int best = LATIN;
    double most = 0;
    for (int who = CHINESE; who <= HINDI; who++) {
      double own = 0, latin = 0;
      int letters = 0;
      boolean kana = false;
      for (Line l : readings.get(who)) {
        // A guess at letters it cannot read comes with little trust.
        if (l.confidence() < 0.5f) continue;
        int mine = 0, plain = 0;
        for (int i = 0; i < l.text().length(); ) {
          int c = l.text().codePointAt(i);
          i += Character.charCount(c);
          Character.UnicodeScript s = Character.UnicodeScript.of(c);
          boolean isKana = s == Character.UnicodeScript.HIRAGANA || s == Character.UnicodeScript.KATAKANA;
          boolean han = s == Character.UnicodeScript.HAN;
          if (who == CHINESE && han || who == JAPANESE && (han || isKana) || who == KOREAN && s == Character.UnicodeScript.HANGUL
              || who == HINDI && s == Character.UnicodeScript.DEVANAGARI) {
            mine++;
            kana |= isKana;
          } else if (s == Character.UnicodeScript.LATIN) plain++;
        }
        letters += mine;
        own += mine * l.confidence();
        latin += plain * l.confidence();
      }
      // Letters both Chinese and Japanese have are Chinese unless the Japanese ones stand beside them.
      if (who == JAPANESE && !kana) continue;
      if (who == JAPANESE) own *= 1.15;
      // One stray letter on an English page (a box, a logo) changes nothing.
      if (letters < 2 || own < latin * 0.1 || own <= most) continue;
      most = own;
      best = who;
    }
    return best;
  }
}
