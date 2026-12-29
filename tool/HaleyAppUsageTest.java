package com.local.haley.agent;
import java.util.List;
import java.util.Map;
final class HaleyAppUsageTest {
    public static void main(String[] args) {
        if (HaleyAppUsage.parse("show my most used apps today") != HaleyAppUsage.Ask.TODAY
                || HaleyAppUsage.parse("list my installed apps") != HaleyAppUsage.Ask.INSTALLED
                || HaleyAppUsage.parse("list my installed apps and text them") != HaleyAppUsage.Ask.NONE)
            throw new AssertionError("exact app query");
        String words = HaleyAppUsage.describe(List.of(Map.of("name", "Test Fixture", "formatted", "8 min")),
                HaleyAppUsage.Ask.TODAY);
        if (!words.contains("Test Fixture, 8 min")) throw new AssertionError(words);
        if (!HaleyAppUsage.describe(List.of(), HaleyAppUsage.Ask.TODAY).contains("didn't return"))
            throw new AssertionError("distinguish empty");
    }
}
