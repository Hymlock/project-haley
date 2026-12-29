package com.local.haley.agent.camera;

final class HaleyCameraLightProofTest {
    public static void main(String[] args) {
        if (HaleyCameraLightProof.confirmed(true, true, false)) throw new AssertionError("not yet settled");
        if (HaleyCameraLightProof.confirmed(true, null, true)) throw new AssertionError("no read-back");
        if (HaleyCameraLightProof.confirmed(true, false, true)) throw new AssertionError("wrong state");
        if (HaleyCameraLightProof.confirmed(false, true, true)) throw new AssertionError("still lit");
        if (!HaleyCameraLightProof.confirmed(true, true, true)) throw new AssertionError("confirmed on");
        if (!HaleyCameraLightProof.confirmed(false, false, true)) throw new AssertionError("confirmed off");
        System.out.println("PASS");
    }
}
