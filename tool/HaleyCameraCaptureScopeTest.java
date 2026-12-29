package com.local.haley.agent.camera;

public final class HaleyCameraCaptureScopeTest {
    private static void require(boolean passed) {
        if (!passed) throw new AssertionError("An unrelated camera turn reached the shutter");
    }

    public static void main(String[] args) {
        var scope = new HaleyCameraCaptureScope();
        Object original = new Object();
        Object newView = new Object();
        long originalTurn = scope.begin();
        require(scope.arm(originalTurn, original, false));
        require(!scope.take(originalTurn, newView, false));
        require(!scope.take(originalTurn, original, true));
        long newTurn = scope.begin();
        require(!scope.arm(originalTurn, original, false));
        require(!scope.take(originalTurn, original, false));
        require(scope.arm(newTurn, newView, true));
        require(!scope.take(null, newView, true));
        require(scope.take(newTurn, newView, true));
        require(!scope.take(newTurn, newView, true));
        long closed = scope.begin();
        require(scope.arm(closed, original, false));
        scope.cancel();
        require(!scope.take(closed, original, false));
        long rebound = scope.begin();
        require(scope.arm(rebound, original, false));
        scope.rebound(original);
        require(!scope.take(rebound, original, false));
        System.out.println("Exact camera preview and one-shot capture checks passed");
    }
}