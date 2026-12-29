package com.local.haley.agent;

public final class HaleyVoiceSampleFenceTest {
    private static void require(boolean passed) {
        if (!passed) throw new AssertionError("A stale voice measurement escaped the fence");
    }

    public static void main(String[] args) {
        var fence = new HaleyVoiceSampleFence();
        long erasedWhileRunning = fence.begin();
        fence.begin(); // Forget or off: new generation and no admitted output.
        require(!fence.publish(erasedWhileRunning));
        require(!fence.confirm(erasedWhileRunning));
        require(fence.receipt() == 0);

        long needsOwnerCheck = fence.begin();
        require(fence.publish(needsOwnerCheck));
        require(fence.receipt() == needsOwnerCheck);
        long nextSpeaker = fence.begin();
        require(fence.publish(nextSpeaker));
        require(!fence.confirm(needsOwnerCheck));
        require(fence.confirm(nextSpeaker));
        require(!fence.confirm(nextSpeaker));

        fence.begin(); // A short request has no candidate and cannot inherit one.
        require(fence.receipt() == 0);
        require(!fence.confirm(nextSpeaker));
        System.out.println("Voice capture, Forget and exact owner-confirmation fence checks passed");
    }
}