package com.local.haley.agent;

import android.content.Context;
import android.hardware.camera2.CameraCharacteristics;
import android.hardware.camera2.CameraManager;
import android.util.Log;

/** The flashlight, the same for the card, her screen and the steps of a request. Needs no permission. */
public final class HaleyTorch {
    /** Switches the back camera's light. True only when Android accepted the switch. */
    public static boolean set(Context context, boolean on) {
        try {
            CameraManager cameras = context.getSystemService(CameraManager.class);
            if (cameras == null) return false;
            String fallback = null;
            for (String id : cameras.getCameraIdList()) {
                CameraCharacteristics about = cameras.getCameraCharacteristics(id);
                if (!Boolean.TRUE.equals(about.get(CameraCharacteristics.FLASH_INFO_AVAILABLE))) continue;
                Integer facing = about.get(CameraCharacteristics.LENS_FACING);
                if (facing != null && facing == CameraCharacteristics.LENS_FACING_BACK) {
                    cameras.setTorchMode(id, on);
                    return true;
                }
                if (fallback == null) fallback = id;
            }
            if (fallback == null) return false;
            cameras.setTorchMode(fallback, on);
            return true;
        } catch (android.hardware.camera2.CameraAccessException | RuntimeException refused) {
            Log.i("HaleyTorch", "refused " + refused.getClass().getSimpleName());
            return false;
        }
    }

    private HaleyTorch() {}
}
