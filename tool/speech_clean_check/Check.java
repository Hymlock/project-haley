// Plain-JDK check of HaleySpeechClean (the app has no JVM unit tests). From the repo root:
//   javac -encoding UTF-8 -d %TEMP%/sc android/app/src/main/java/com/local/haley/agent/HaleySpeechClean.java android/app/src/main/java/com/local/haley/agent/HaleyNumberWords.java tool/speech_clean_check/Check.java
//   java -cp %TEMP%/sc Check   (prints ALL OK)
import com.local.haley.agent.HaleySpeechClean;
public class Check {
  static int bad = 0;
  static void eq(String in, String want) {
    String got = HaleySpeechClean.forSpeech(in);
    if (!got.equals(want)) { bad++; System.out.println("FAIL [" + in + "] -> [" + got + "] want [" + want + "]"); }
    if (!HaleySpeechClean.forSpeech(got).equals(got)) { bad++; System.out.println("NOT IDEMPOTENT [" + got + "]"); }
  }
  public static void main(String[] a) {
    eq("Great job! 🎉👍🏽 Have fun 🇺🇸 :)", "Great job! Have fun");
    eq("I ❤️ this 👨‍👩‍👧", "I this");
    eq("🔥🔥🔥", "");
    eq("She said \"hello\" and «bonjour».", "She said hello and bonjour.");
    eq("It’s the ‘best’ (really) [maybe] {ok}.", "It's the best really maybe ok.");
    eq("Battery at 80%.", "Battery at eighty percent.");
    eq("It costs $5.99, or $1.", "It costs five dollars and ninety-nine cents, or one dollar.");
    eq("£20 and €3", "twenty pounds and three euros");
    eq("Salt & pepper", "Salt and pepper");
    eq("It is 72°F outside, 22 °C inside.", "It is seventy-two degrees Fahrenheit outside, twenty-two degrees Celsius inside.");
    eq("Room #4, 2 + 2 = 4", "Room number four, two plus two equals four");
    eq("Open 9-5 pm, ~10 people", "Open nine to five P M, about ten people");
    eq("Home → Settings and/or Wi-Fi", "Home to Settings and or Wi-Fi");
    eq("Wait... really — yes", "Wait. really, yes");
    eq("See https://example.invalid/x?y=1 now", "See a link now");
    eq("## Options\n- **Luna**\n- _Pearl_", "Options. Luna. Pearl");
    eq("[Haley manual](https://example.invalid/a_b) is here", "Haley manual is here");
    eq("Here:\n```dart\nprint(1);\n```", "Here: There is a code example on screen.");
    // Numbers are said as words: a voice with no rule for digits skips them.
    eq("It is currently Sunday, December 6, 2026 at 10:19 PM.", "It is currently Sunday, December sixth, twenty twenty-six at ten nineteen P M.");
    eq("It is 10:05 PM on Sunday, December 6, 2026.", "It is ten oh five P M on Sunday, December sixth, twenty twenty-six.");
    eq("Alarm set for 7:00 AM.", "Alarm set for seven A M.");
    eq("The meeting is at 14:30.", "The meeting is at fourteen thirty.");
    eq("Timer for 90 minutes, 3.5 miles, 1,250 files.", "Timer for ninety minutes, three point five miles, one thousand two hundred fifty files.");
    eq("You have 112.4 gigabytes free out of 512.", "You have one hundred twelve point four gigabytes free out of five hundred twelve.");
    eq("Step 2 of 8, the 3rd one, born in 1999 and 2005.", "Step two of eight, the third one, born in nineteen ninety-nine and two thousand five.");
    eq("Call 555-867-5309 or code 004521.", "Call five five five eight six seven five three zero nine or code zero zero four five two one.");
    eq("On the 4th of July, 2000 people came.", "On the fourth of July, two thousand people came.");
    eq("Wake me at 6 am, not 6pm.", "Wake me at six A M, not six P M.");
    eq("0 new, 15 old, 100 total, 1,000,000 ever.", "zero new, fifteen old, one hundred total, one million ever.");
    System.out.println(bad == 0 ? "ALL OK" : bad + " failures");
  }
}
