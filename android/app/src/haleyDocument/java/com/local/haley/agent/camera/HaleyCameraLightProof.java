package com.local.haley.agent.camera;

/** The camera light is considered changed only when CameraX completes and reports the target. */
final class HaleyCameraLightProof {
    private HaleyCameraLightProof() {}

    static boolean confirmed(boolean requested, Boolean actual, boolean completed) {
        return completed && actual != null && actual == requested;
    }
}
