package com.local.haley.agent;

public class HaleyNotificationGrantTest {
    private static void check(boolean want, String setting, String pkg, String cls) {
        if (HaleyNotificationGrant.listed(setting, pkg, cls) != want) {
            throw new AssertionError("Incorrect exact grant read for fixture");
        }
    }
    public static void main(String[] args) {
        String p = "com.example.assistant";
        String c = p + ".Reader";
        check(false, null, p, c);
        check(false, "", p, c);
        check(true, "other/.Listener:" + p + "/" + c, p, c);
        check(true, p + "/.Reader:other/.Listener", p, c);
        check(false, p + "/.DifferentReader", p, c);
        check(false, "other/" + c, p, c);
        check(false, p + "extra/" + c, p, c);
        check(false, p + "/.Reader2", p, c);
        check(false, p + "/" + c + "/extra", p, c);
        check(true, p + "/com.example.upstream.RealReader", p, "com.example.upstream.RealReader");
        check(false, p + "/.RealReader", p, "com.example.upstream.RealReader");
        System.out.println("11 notification component fixture checks passed.");
    }
}