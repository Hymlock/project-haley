package com.local.haley.agent.camera;

public final class HaleyCameraZoomProofTest {
  private static void require(boolean value, String expected) {
    if (!value) throw new AssertionError(expected);
  }

  public static void main(String[] args) {
    require(HaleyCameraZoomProof.target(1, 4, 1, 2, 1) == 2, "absolute zoom");
    require(HaleyCameraZoomProof.target(.5f, 4, 2, 0, .5f) == 1, "relative zoom");
    require(HaleyCameraZoomProof.target(.5f, 4, 1, 8, 1) == 4, "clamped upper bound");
    require(HaleyCameraZoomProof.target(.5f, 4, 1, .2f, 1) == .5f, "clamped lower bound");
    require(HaleyCameraZoomProof.target(1, 1, 1, 2, 1) == 0, "fixed lens");
    require(HaleyCameraZoomProof.target(1, 4, 1, 0, 0) == 0, "bad gesture");
    require(HaleyCameraZoomProof.target(1, 4, 1, Float.NaN, 1) == 0, "bad target");
    require(!HaleyCameraZoomProof.matches(2, null), "no observed ratio is not success");
    require(!HaleyCameraZoomProof.matches(2, 1f), "old ratio is not success");
    require(!HaleyCameraZoomProof.matches(2, 2.2f), "different ratio is not success");
    require(HaleyCameraZoomProof.matches(2, 2.001f), "verified ratio");
    System.out.println("11 camera zoom checks passed");
  }
}
