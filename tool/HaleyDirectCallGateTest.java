package com.local.haley.agent;

public class HaleyDirectCallGateTest {
    private static void check(boolean expected, boolean actual) {
        if (expected != actual) throw new AssertionError("Unexpected direct call decision");
    }

    public static void main(String[] args) {
        var on = new java.util.concurrent.atomic.AtomicBoolean(true);
        var grant = new java.util.concurrent.atomic.AtomicBoolean(true);
        Object plannedDirect = Boolean.TRUE;
        check(true, HaleyDirectCallGate.allowed(plannedDirect, on::get, grant::get));
        on.set(false); // Same result, but permission was turned off before dispatch.
        check(false, HaleyDirectCallGate.allowed(plannedDirect, on::get, grant::get));
        on.set(true);
        grant.set(false);
        check(false, HaleyDirectCallGate.allowed(plannedDirect, on::get, grant::get));
        grant.set(true);
        check(false, HaleyDirectCallGate.allowed(null, on::get, grant::get));
        check(false, HaleyDirectCallGate.allowed("true", on::get, grant::get));
        check(false, HaleyDirectCallGate.allowed(plannedDirect, () -> { throw new ClassCastException(); }, grant::get));
        check(false, HaleyDirectCallGate.allowed(plannedDirect, on::get, () -> { throw new SecurityException(); }));
        check(true, HaleyDirectCallGate.allowed(plannedDirect, on::get, grant::get));
        System.out.println("8 direct-call dispatch policy checks passed; no phone actions.");
    }
}