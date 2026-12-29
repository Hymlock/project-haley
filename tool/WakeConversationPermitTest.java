package com.local.haley.agent;
public final class WakeConversationPermitTest {
    private static void check(boolean ok) { if (!ok) throw new AssertionError(); }
    public static void main(String[] args) {
        WakeConversationPermit p = new WakeConversationPermit();
        check(!p.consume(null,1) && p.forward("forged",1)==null);
        String match=p.issue(5), launch=p.forward(match,6);
        check(launch!=null && p.forward(match,6)==null && !p.consume(match,7));
        check(!new WakeConversationPermit().consume(launch,7));
        check(p.consume(launch,7) && !p.consume(launch,7));
        match=p.issue(10); launch=p.forward(match,11);
        check(!p.consume(launch,12010));
        match=p.issue(20); launch=p.forward(match,21);
        p.clear(); check(!p.consume(launch,22));
        System.out.println("PASS ordinary launch, cold process, forged/stale permits, stop, expiry, single handoff");
    }
}
