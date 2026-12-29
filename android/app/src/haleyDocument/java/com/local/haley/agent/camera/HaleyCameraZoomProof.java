package com.local.haley.agent.camera;

/** Bounded local lens targets and observed ratio, independent of CameraX. */
final class HaleyCameraZoomProof {
  private HaleyCameraZoomProof() {}

  static float target(float min, float max, float current, float absolute, float step) {
    if (!Float.isFinite(min) || !Float.isFinite(max) || !Float.isFinite(current)
        || !Float.isFinite(absolute) || !Float.isFinite(step)
        || min <= 0 || max <= min || current <= 0 || (absolute <= 0 && step <= 0)) return 0;
    return Math.max(min, Math.min(max, absolute > 0 ? absolute : current * step));
  }

  static boolean matches(float target, Float observed) {
    return Float.isFinite(target) && target > 0 && observed != null
        && Float.isFinite(observed) && observed > 0
        && Math.abs(observed - target) <= Math.max(0.01f, target * 0.005f);
  }
}
