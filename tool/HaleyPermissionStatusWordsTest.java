package com.local.haley.agent;

import static com.local.haley.agent.HaleyPermissionStatusWords.Check.*;

public class HaleyPermissionStatusWordsTest {
    private static void expect(Object want, Object got) {
        if (!want.equals(got)) throw new AssertionError(want + " != " + got);
    }
    public static void main(String[] args) {
        expect(SUMMARY, HaleyPermissionStatusWords.parse("Please show me Haley’s permissions status."));
        expect(SCREEN_CONTROL, HaleyPermissionStatusWords.parse("Is screen control connected?"));
        expect(BUBBLE_PERMISSION, HaleyPermissionStatusWords.parse("Check the floating bubble permission status."));
        expect(CALENDAR, HaleyPermissionStatusWords.parse("Does Haley have calendar access?"));
        for (String ignored : new String[] {"enable screen control", "open permissions",
                "show the floating bubble", "is the bubble visible", "is calendar access on and add an event",
                "describe the text 'check permissions status'", "disable calendar access"}) {
            expect(NONE, HaleyPermissionStatusWords.parse(ignored));
        }
        expect("enabled in Android but disconnected", HaleyPermissionStatusWords.screenStatus(false, true));
        expect("on", HaleyPermissionStatusWords.screenStatus(true, true));
        expect("off", HaleyPermissionStatusWords.screenStatus(true, false));
        expect("not reported", HaleyPermissionStatusWords.status(null));
        expect("off", HaleyPermissionStatusWords.status(false));
        expect("on", HaleyPermissionStatusWords.status(true));
        System.out.println("17 permission grammar/readback checks passed.");
    }
}