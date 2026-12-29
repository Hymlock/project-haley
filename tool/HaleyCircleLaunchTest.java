package com.local.haley.agent.camera;

public final class HaleyCircleLaunchTest {
    private static int checked;

    private static void check(boolean result) {
        checked++;
        if (!result) throw new AssertionError("Circle launch assertion " + checked);
    }

    public static void main(String[] args) {
        var handoff = new HaleyCircleLaunch<String>();
        String old = handoff.stage("first capture");
        String recent = handoff.stage("replacement capture");
        check(!old.equals(recent));
        check(handoff.claim(old) == null);
        check(!handoff.clear(old));
        check(!handoff.held(recent));
        check("replacement capture".equals(handoff.claim(recent)));
        check(handoff.held(recent));
        check(handoff.claim(recent) == null);
        check(handoff.clear(recent));
        check(!handoff.held(recent));
        check(handoff.claim(recent) == null);
        String closed = handoff.stage("closed before display");
        check(handoff.clear(closed));
        check(handoff.claim(closed) == null);
        check(!handoff.held(closed));
        String later = handoff.stage("fresh after close");
        check(handoff.claim(null) == null);
        check("fresh after close".equals(handoff.claim(later)));
        System.out.println(checked + " Circle launch identity assertions passed.");
    }
}
